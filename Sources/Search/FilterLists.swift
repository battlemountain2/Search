import Foundation
import WebKit

/// Runtime manager for Shield's built-in filter lists (`ShieldLists`).
///
/// Mirrors `CustomFilters`: restores cached rule lists from `WKContentRuleListStore`
/// using `PackManifest` / `CachedInput` fingerprints, compiles updated or uncached
/// lists off the main thread, installs the resulting lists into `Shield`, and
/// refreshes enabled lists in the background every 24 hours.
@MainActor
final class FilterLists: ObservableObject {
    static let shared = FilterLists()
    private static let attemptsKey = "shield.filterListAttempts"
    private static let failureBackoff: TimeInterval = 5 * 60

    @Published private(set) var enabledStates: [ShieldListKind: Bool]
    @Published private(set) var ruleCount = 0
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var refreshing = false
    @Published private(set) var compiling = false
    @Published private(set) var trouble: String?

    var enabledKinds: [ShieldListKind] {
        ShieldListKind.allCases.filter { isEnabled($0) }
    }

    private let settings: UserDefaults
    private let cache: URL
    private let store: WKContentRuleListStore?
    private let shield: Shield
    private let onPrepare: () -> Void
    private let fetch: (@Sendable (URL) async throws -> Data)?
    private var attempts: [String: Double]
    private var sessionAttempts: [ShieldListKind: TimeInterval] = [:]
    private var failedKinds: Set<ShieldListKind> = []
    private var started = false
    private var compilation: Task<Void, Never>?
    private var pendingInput: ShieldLists.CachedInput?
    private var installed: [String: WKContentRuleList] = [:]
    private var activeFingerprint: String?
    private var revision = 0
    private var refresh: Task<Void, Never>?
    private var nextRefresh: Task<Void, Never>?
    private var forceRefresh = false
    private var compileTrouble: String?

    private convenience init() {
        self.init(
            settings: Store.settings,
            cache: ShieldLists.cacheFolder,
            store: WKContentRuleListStore.default(),
            shield: .shared
        )
    }

    init(
        settings: UserDefaults,
        cache: URL,
        store: WKContentRuleListStore?,
        shield: Shield,
        onPrepare: @escaping () -> Void = {},
        fetch: (@Sendable (URL) async throws -> Data)? = nil
    ) {
        self.settings = settings
        self.cache = cache
        self.store = store
        self.shield = shield
        self.onPrepare = onPrepare
        self.fetch = fetch
        var states: [ShieldListKind: Bool] = [:]
        for kind in ShieldListKind.allCases {
            if settings.object(forKey: kind.defaultsKey) == nil {
                states[kind] = true
            } else {
                states[kind] = settings.bool(forKey: kind.defaultsKey)
            }
        }
        self.enabledStates = states
        self.attempts = settings.dictionary(forKey: Self.attemptsKey) as? [String: Double] ?? [:]
    }

    func start() {
        guard !started else { return }
        started = true
        refreshLastUpdated()
        let kinds = enabledKinds
        if !kinds.isEmpty {
            let input = ShieldLists.cachedInput(kinds, custom: "", in: cache)
            if !input.lists.isEmpty {
                shield.setRestoringFilterLists(true)
                compile(initialInput: input)
            }
        }
        update(force: false)
    }

    func stop() {
        started = false
        revision += 1
        nextRefresh?.cancel()
        nextRefresh = nil
        refresh?.cancel()
        refresh = nil
        compilation?.cancel()
        compilation = nil
        pendingInput = nil
        refreshing = false
        compiling = false
        forceRefresh = false
        shield.setRestoringFilterLists(false)
    }

    func isEnabled(_ kind: ShieldListKind) -> Bool {
        enabledStates[kind] ?? true
    }

    func setEnabled(_ value: Bool, for kind: ShieldListKind) {
        guard isEnabled(kind) != value else { return }
        enabledStates[kind] = value
        settings.set(value, forKey: kind.defaultsKey)
        refreshLastUpdated()
        if value {
            sessionAttempts[kind] = nil
            compile()
            update(force: false)
        } else {
            failedKinds.remove(kind)
            syncTrouble()
            if enabledKinds.isEmpty {
                nextRefresh?.cancel()
                nextRefresh = nil
                refresh?.cancel()
                refresh = nil
                refreshing = false
                forceRefresh = false
            }
            compile()
            scheduleRefresh()
        }
    }

    func updateNow() {
        update(force: true)
    }

    private func isDue(_ kind: ShieldListKind, cutoff: TimeInterval) -> Bool {
        let file = ShieldLists.cacheFile(for: kind, in: cache)
        guard FileManager.default.fileExists(atPath: file.path) else {
            return (sessionAttempts[kind] ?? 0) <= cutoff
        }
        return max(attempts[kind.rawValue] ?? 0, sessionAttempts[kind] ?? 0) <= cutoff
    }

    private func update(force: Bool) {
        if force { forceRefresh = true }
        guard !enabledKinds.isEmpty else {
            forceRefresh = false
            scheduleRefresh()
            return
        }
        guard refresh == nil else { return }

        let now = Date().timeIntervalSince1970
        let cutoff = now - ShieldLists.refreshInterval
        let initialDue = forceRefresh ? enabledKinds : enabledKinds.filter { isDue($0, cutoff: cutoff) }
        guard !initialDue.isEmpty else {
            forceRefresh = false
            scheduleRefresh()
            return
        }

        nextRefresh?.cancel()
        nextRefresh = nil
        refreshing = true
        refresh = Task {
            defer {
                refresh = nil
                refreshing = false
                forceRefresh = false
                scheduleRefresh()
            }
            while !Task.isCancelled {
                let currentNow = Date().timeIntervalSince1970
                let currentCutoff = currentNow - ShieldLists.refreshInterval
                let isForced = forceRefresh
                forceRefresh = false
                let due = isForced
                    ? enabledKinds
                    : enabledKinds.filter { isDue($0, cutoff: currentCutoff) }
                guard !due.isEmpty else { break }

                let outcome = await ShieldLists.fetchKinds(due, in: cache, fetch: fetch)
                guard !Task.isCancelled else { return }

                let finishedAt = Date().timeIntervalSince1970
                for kind in outcome.succeeded {
                    attempts[kind.rawValue] = finishedAt
                    sessionAttempts[kind] = finishedAt
                    failedKinds.remove(kind)
                }
                // Backdate failed session attempts so failed fetches retry after failureBackoff instead of waiting 24h.
                let failedAttempt = finishedAt - ShieldLists.refreshInterval + Self.failureBackoff
                for kind in outcome.failed {
                    sessionAttempts[kind] = failedAttempt
                    if isEnabled(kind) {
                        failedKinds.insert(kind)
                    }
                }
                if !outcome.succeeded.isEmpty {
                    settings.set(attempts, forKey: Self.attemptsKey)
                }
                refreshLastUpdated()
                syncTrouble()

                if outcome.succeeded.contains(where: { isEnabled($0) }) {
                    compile()
                }
            }
        }
    }

    private func scheduleRefresh() {
        nextRefresh?.cancel()
        nextRefresh = nil
        let kinds = enabledKinds
        guard refresh == nil, !kinds.isEmpty else { return }
        let earliest = kinds.map { kind -> TimeInterval in
            let file = ShieldLists.cacheFile(for: kind, in: cache)
            let persisted = FileManager.default.fileExists(atPath: file.path) ? (attempts[kind.rawValue] ?? 0) : 0
            return max(persisted, sessionAttempts[kind] ?? 0)
        }.min() ?? 0
        let seconds = max(0, earliest + ShieldLists.refreshInterval - Date().timeIntervalSince1970)
        nextRefresh = Task {
            do { try await Task.sleep(for: .seconds(min(ShieldLists.refreshInterval, seconds))) }
            catch { return }
            nextRefresh = nil
            update(force: false)
        }
    }

    private func refreshLastUpdated() {
        var latest: Date?
        for kind in enabledKinds {
            let file = ShieldLists.cacheFile(for: kind, in: cache)
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                if latest == nil || date > latest! { latest = date }
            }
        }
        lastUpdated = latest
    }

    private func syncTrouble() {
        let activeFailed = ShieldListKind.allCases.filter { failedKinds.contains($0) && isEnabled($0) }
        let fetchMessage: String?
        if activeFailed.isEmpty {
            fetchMessage = nil
        } else if activeFailed.count == 1 {
            fetchMessage = "Couldn't update \(activeFailed[0].title)"
        } else {
            fetchMessage = "Couldn't update \(activeFailed.count) filter lists"
        }
        trouble = compileTrouble ?? fetchMessage
    }

    private func restore(_ manifest: ShieldLists.PackManifest) async -> [WKContentRuleList]? {
        guard Set(manifest.packs.map(\.identifier)).count == manifest.packs.count else { return nil }
        var lists: [WKContentRuleList] = []
        for pack in manifest.packs {
            guard pack.identifier.hasPrefix(ShieldLists.cachePrefix), let store,
                  let list = try? await store.contentRuleList(forIdentifier: pack.identifier) else { return nil }
            lists.append(list)
        }
        return lists
    }

    private func install(_ lists: [WKContentRuleList], count: Int, fingerprint: String) {
        installed = Dictionary(uniqueKeysWithValues: lists.map { ($0.identifier, $0) })
        activeFingerprint = fingerprint
        shield.setFilterLists(lists)
        ruleCount = count
        compileTrouble = nil
        syncTrouble()
    }

    private func clearInstalled() async {
        installed.removeAll()
        activeFingerprint = nil
        ruleCount = 0
        compileTrouble = nil
        syncTrouble()
        compiling = false
        shield.setFilterLists([])
        ShieldLists.removePackManifest(in: cache)
        await removeUnusedStoreLists(keeping: [])
        shield.setRestoringFilterLists(false)
    }

    private func compile(initialInput: ShieldLists.CachedInput? = nil) {
        revision += 1
        pendingInput = initialInput
        guard compilation == nil else { return }
        compilation = Task {
            defer {
                compilation = nil
                compiling = false
                shield.setRestoringFilterLists(false)
            }
            prepare: while !Task.isCancelled {
                let current = revision
                let kinds = enabledKinds
                if kinds.isEmpty {
                    pendingInput = nil
                    await clearInstalled()
                    if current == revision { break }
                    continue
                }

                let input = pendingInput ?? ShieldLists.cachedInput(kinds, custom: "", in: cache)
                pendingInput = nil

                if input.lists.isEmpty {
                    await clearInstalled()
                    if current == revision { break }
                    continue
                }

                if activeFingerprint == input.fingerprint {
                    compileTrouble = nil
                    syncTrouble()
                    shield.setRestoringFilterLists(false)
                    if current == revision { break }
                    continue
                }

                if let manifest = ShieldLists.packManifest(for: input.fingerprint, in: cache),
                   let restored = await restore(manifest) {
                    guard current == revision else { continue }
                    let count = manifest.packs.reduce(0) { $0 + $1.count }
                    install(restored, count: count, fingerprint: input.fingerprint)
                    shield.setRestoringFilterLists(false)
                    await removeUnusedStoreLists(keeping: Set(restored.map(\.identifier)))
                    if current == revision { break }
                    continue
                }
                guard current == revision else { continue }

                if !compiling { compiling = true }
                onPrepare()
                let output = await Task.detached(priority: .utility) {
                    input.compile()
                }.value
                guard current == revision else { continue }

                if output.chunks.isEmpty {
                    install([], count: 0, fingerprint: input.fingerprint)
                    ShieldLists.savePackManifest(
                        ShieldLists.PackManifest(fingerprint: input.fingerprint, packs: []),
                        in: cache
                    )
                    compiling = false
                    shield.setRestoringFilterLists(false)
                    await removeUnusedStoreLists(keeping: [])
                    if current == revision { break }
                    continue
                }

                guard let store else {
                    compileTrouble = "WebKit has nowhere to compile filter lists"
                    syncTrouble()
                    compiling = false
                    shield.setRestoringFilterLists(false)
                    if current == revision { break }
                    continue
                }

                var compiled: [(WKContentRuleList, Int)] = []
                for chunk in output.chunks {
                    guard current == revision else { continue prepare }
                    if let existing = installed[chunk.identifier] {
                        compiled.append((existing, chunk.count))
                    } else {
                        compiled += await ShieldLists.compileResilient(chunk, store: store)
                    }
                    guard current == revision else { continue prepare }
                }

                if compiled.isEmpty {
                    compileTrouble = "Preparing filter lists failed"
                    syncTrouble()
                    compiling = false
                    shield.setRestoringFilterLists(false)
                    if current == revision { break }
                    continue
                }

                let lists = compiled.map(\.0)
                let packs = compiled.map { ShieldLists.PackManifest.Pack(identifier: $0.0.identifier, count: $0.1) }
                let totalCount = packs.reduce(0) { $0 + $1.count }
                install(lists, count: totalCount, fingerprint: input.fingerprint)
                ShieldLists.savePackManifest(
                    ShieldLists.PackManifest(fingerprint: input.fingerprint, packs: packs),
                    in: cache
                )
                compiling = false
                shield.setRestoringFilterLists(false)
                await removeUnusedStoreLists(keeping: Set(lists.map(\.identifier)))
                if current == revision { break }
            }
        }
    }

    private func removeUnusedStoreLists(keeping active: Set<String>) async {
        guard let store else { return }
        for old in await store.availableIdentifiers() ?? []
            where old.hasPrefix(ShieldLists.cachePrefix) && !active.contains(old) {
            try? await store.removeContentRuleList(forIdentifier: old)
        }
    }
}
