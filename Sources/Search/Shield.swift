import CryptoKit
import WebKit

// The ad blocker. Prepared at launch so pages start lighter, combining a
// fast built-in core rule list with compiled uBO/EasyList/EasyPrivacy filter
// lists and user custom rules inside WebKit's native networking process.

@MainActor
final class Shield: ObservableObject {
    static let shared = Shield()

    private let store: WKContentRuleListStore?

    convenience init() {
        self.init(store: WKContentRuleListStore.default())
    }

    init(store: WKContentRuleListStore?) {
        self.store = store
        self.lastUpdated = Store.settings.object(forKey: "shield.lists.updatedAt") as? Date
    }

    private(set) var list: WKContentRuleList?
    private(set) var extraLists: [WKContentRuleList] = []
    private var waiting: [WKUserContentController] = []
    private var preparing = false
    private var filterTask: Task<Void, Never>?

    var onListsChanged: (() -> Void)?

    private var held: [() -> Void] = []
    private var settled = false

    /// Runs `load` now, or, while the core list is being prepared, once it is
    /// ready, compiling it failed, or a second has passed.
    func whenReady(_ load: @escaping () -> Void) {
        guard !settled, preparing, enabled else { return load() }
        if held.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { self?.release() }
            }
        }
        held.append(load)
    }

    private func release() {
        settled = true
        let loads = held
        held = []
        loads.forEach { $0() }
    }

    @Published private(set) var trouble: String?
    @Published private(set) var coreRuleCount: Int = 0
    @Published private(set) var extraRuleCount: Int = 0
    @Published private(set) var listUpdating = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var listStatus: String = ""

    var totalRuleCount: Int { coreRuleCount + extraRuleCount }

    var enabled = true

    private(set) var paused: Set<String> = Set(
        Store.settings.stringArray(forKey: "shield.paused") ?? []
    )

    func isPaused(on host: String?) -> Bool {
        guard let host else { return false }
        return paused.contains(host)
    }

    func pause(_ host: String, _ off: Bool) {
        if off { paused.insert(host) } else { paused.remove(host) }
        Store.settings.set(Array(paused).sorted(), forKey: "shield.paused")
    }

    /// Before each page: all active Shield rule lists go on or off for the site.
    func tune(_ controller: WKUserContentController, for host: String?) {
        guard list != nil else { return }
        set(controller, on: enabled && !isPaused(on: host))
    }

    private let holding = NSMapTable<WKUserContentController, NSNumber>.weakToStrongObjects()
    private let holdingExtras = NSMapTable<WKUserContentController, NSArray>.weakToStrongObjects()

    private func set(_ controller: WKUserContentController, on: Bool, again: Bool = false) {
        guard let list else { return }
        let previouslyOn = holding.object(forKey: controller)?.boolValue
        let previousExtras = (holdingExtras.object(forKey: controller) as? [WKContentRuleList]) ?? []
        let extrasChanged = previousExtras.map(\.identifier) != extraLists.map(\.identifier)
        if !again, !extrasChanged, previouslyOn == on { return }

        controller.remove(list)
        for old in previousExtras { controller.remove(old) }

        if on {
            controller.add(list)
            for extra in extraLists { controller.add(extra) }
            holdingExtras.setObject(extraLists as NSArray, forKey: controller)
        } else {
            holdingExtras.removeObject(forKey: controller)
        }
        holding.setObject(NSNumber(value: on), forKey: controller)
    }

    /// Third parties whose only job is to watch, fingerprint, serve ads, or push popunders.
    private static let unwanted = [
        // Google & Meta ad / analytics stack
        "doubleclick.net", "googlesyndication.com", "googleadservices.com",
        "googletagservices.com", "google-analytics.com", "googletagmanager.com",
        "adservice.google.com", "pagead2.googlesyndication.com", "tpc.googlesyndication.com",
        "connect.facebook.net", "ads-twitter.com", "analytics.twitter.com",
        "analytics.tiktok.com", "ads.tiktok.com", "ads.linkedin.com", "snapads.com",
        "ads.pinterest.com", "ads.reddit.com", "alb.reddit.com",
        // Major ad exchanges, DSPs, SSPs & header bidding
        "amazon-adsystem.com", "adnxs.com", "adsrvr.org", "criteo.com", "criteo.net",
        "taboola.com", "outbrain.com", "rubiconproject.com", "pubmatic.com",
        "openx.net", "casalemedia.com", "smartadserver.com", "sharethrough.com",
        "indexww.com", "bidswitch.net", "33across.com", "teads.tv", "moatads.com",
        "adroll.com", "adform.net", "adform.com", "adtech.de", "adtechus.com",
        "advertising.com", "bidtellect.com", "connatix.com", "doubleverify.com",
        "everesttech.net", "flashtalking.com", "gumgum.com", "innovid.com",
        "integralads.com", "iasds01.com", "kargo.com", "lijit.com", "liveintent.com",
        "mathtag.com", "media.net", "mediavine.com", "mgid.com", "nativo.com",
        "revcontent.com", "raptive.com", "adthrive.com", "rtbhouse.com",
        "serving-sys.com", "simplifi.fi", "sitescout.com", "sonobi.com",
        "spotxchange.com", "triplelift.com", "turn.com", "yieldmo.com", "zemanta.com",
        "yieldlab.net", "contextweb.com", "pubnation.com", "ezoic.net",
        "adlightning.com", "thetradedesk.com", "smaato.net", "inmobi.com",
        // Analytics, session replay, telemetry, fingerprinting & attribution
        "scorecardresearch.com", "quantserve.com", "quantcount.com", "chartbeat.com",
        "hotjar.com", "mouseflow.com", "fullstory.com", "clarity.ms", "logrocket.com",
        "mixpanel.com", "amplitude.com", "segment.com", "segment.io", "heap.io",
        "heapanalytics.com", "branch.io", "appsflyer.com", "adjust.com", "kochava.com",
        "singular.net", "bugsnag.com", "newrelic.com", "nr-data.net", "omtrdc.net",
        "2o7.net", "demdex.net", "krxd.net", "bluekai.com", "crwdcntrl.net",
        "liveramp.com", "rlcdn.com", "rkdms.com", "tapad.com", "zeotap.com",
        "exelator.com", "agkn.com", "adsymptotic.com", "optimizely.com", "pardot.com",
        "marketo.net", "mktoresp.com", "hs-analytics.net", "hsadspixel.net",
        "skimresources.com", "viglink.com", "narrativ.com",
        // Anti-adblock, popunders & ad-delivery networks
        "intergient.com", "btloader.com", "ad-delivery.net", "mentorsticks.com",
        "dns-finder.com", "confiant-integrations.net", "cloudflareinsights.com",
        "smartclip.net", "imrworldwide.com", "admiral.com", "getadmiral.com",
        "blockthrough.com", "exoclick.com", "popads.net", "popcash.net",
        "propellerads.com", "juicyads.com", "trafficjunky.com", "hilltopads.net",
    ]

    /// Generic ad containers safely matched across sites.
    private static let slots = [
        ".adsbygoogle", "ins.adsbygoogle", "[id^=\"google_ads_\"]",
        "[id^=\"div-gpt-ad\"]", "[id^=\"taboola-\"]", "#taboola-below-article",
        ".taboola-container", ".OUTBRAIN", "[data-ad-slot]", "[data-ad-unit]",
        "[data-google-query-id]", "amp-ad", "amp-embed",
        "iframe[src*=\"doubleclick.net\"]", "iframe[src*=\"googlesyndication\"]",
        "iframe[src*=\"amazon-adsystem\"]", "iframe[src*=\"taboola.com\"]",
        "iframe[src*=\"outbrain.com\"]",
        ".ad-slot", ".ad-slot-container", ".top-banner-ad-container",
        ".ad-leaderboard", ".ad-billboard", ".ad-giga", ".ad-mpu", ".ad-mrec",
        ".ad-unit", ".adunit", ".adslot", ".dfp-ad", ".gpt-ad", ".w_ad",
    ]

    private static let slotsBySite: [(sites: [String], selector: String)] = [
        (["*as.com", "*elpais.com"], ".ad"),
        (["*theguardian.com"], ".top-fronts-banner-ad-container"),
        (["*independent.co.uk", "*the-independent.com"], "#billboard-wrapper"),
        (["*cnn.com"], ".ad-slot-header__wrapper"),
        (["*albumoftheyear.org"], ".headerAd, .homePageAdSquare"),
        (["*twitch.tv"], ".stream-display-ad__container, .tw-ad-banner"),
        (["*fandom.com"], ".top-ads-container, .bottom-ads-container, .rail-module__ad"),
    ]

    private static let reddit = [
        "shreddit-ad-post", "shreddit-comments-page-ad", "shreddit-sidebar-ad",
        "shreddit-dynamic-ad-link", "comment-tree-ad", ".promotedlink",
    ]

    static var redditSites: [String] {
        let extra = Store.testing ? (Store.settings.stringArray(forKey: "test.redditHosts") ?? []) : []
        return ["*reddit.com"] + extra.map { "*" + $0 }
    }

    static func networkFilter(for domain: String) -> String {
        let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
        return "^https?://([^/]+\\.)?\(escaped)[:/]"
    }

    func compile() {
        guard list == nil, !preparing else { return }
        trouble = nil
        var rules: [[String: Any]] = Shield.unwanted.map { domain in
            [
                "trigger": [
                    "url-filter": Shield.networkFilter(for: domain),
                    "load-type": ["third-party"],
                ],
                "action": ["type": "block"],
            ]
        }
        rules.append([
            "trigger": ["url-filter": ".*"],
            "action": ["type": "css-display-none", "selector": Shield.slots.joined(separator: ", ")],
        ])
        rules += YouTubeAds.rules
        rules += SoundCloudAds.rules
        rules += Shield.slotsBySite.map { entry in
            [
                "trigger": ["url-filter": ".*", "if-domain": entry.sites],
                "action": ["type": "css-display-none", "selector": entry.selector],
            ]
        }
        rules.append([
            "trigger": ["url-filter": ".*", "if-domain": Shield.redditSites],
            "action": ["type": "css-display-none", "selector": Shield.reddit.joined(separator: ", ")],
        ])

        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else {
            trouble = "Couldn't build the block list"
            return
        }

        guard let store else {
            trouble = "WebKit has nowhere to compile it"
            return
        }
        coreRuleCount = rules.count
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let identifier = "office-shield-" + hash
        preparing = true
        store.lookUpContentRuleList(forIdentifier: identifier) { [weak self] found, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let found {
                    self.ready(found, store: store, identifier: identifier)
                } else {
                    store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { [weak self] compiled, error in
                        MainActor.assumeIsolated {
                            guard let self else { return }
                            guard let compiled else {
                                self.preparing = false
                                self.trouble = error?.localizedDescription ?? "Compiling the block list failed"
                                self.release()
                                return
                            }
                            self.ready(compiled, store: store, identifier: identifier)
                        }
                    }
                }
            }
        }
    }

    private func ready(_ compiled: WKContentRuleList, store: WKContentRuleListStore, identifier: String) {
        preparing = false
        list = compiled
        if enabled { waiting.forEach { set($0, on: true, again: true) } }
        waiting = []
        release()
        store.getAvailableContentRuleListIdentifiers { identifiers in
            for old in identifiers ?? [] where old != identifier && (old == "office-shield" || (old.hasPrefix("office-shield-") && !old.hasPrefix("office-shield-ext-"))) {
                store.removeContentRuleList(forIdentifier: old) { _ in }
            }
        }
        loadFilterLists(forceFetch: false)
    }

    /// Reads enabled external filter lists + custom filters, fetches updates if due,
    /// compiles them off-thread into WKContentRuleList chunks, and activates them.
    func loadFilterLists(forceFetch: Bool = false) {
        let previous = filterTask
        previous?.cancel()
        let prefs = Shared.prefs
        guard prefs.shieldEnhanced else {
            extraLists = []
            extraRuleCount = 0
            listUpdating = false
            listStatus = "Core shield only"
            onListsChanged?()
            return
        }

        let enabledKinds = enabledListKinds(from: prefs)
        let custom = prefs.shieldCustomFilters
        let staleCache = lastUpdated.map { Date().timeIntervalSince($0) > ShieldLists.refreshInterval } ?? true
        let hasCachedLists = enabledKinds.contains { FileManager.default.fileExists(atPath: ShieldLists.cacheFile(for: $0).path) }
        let shouldFetch = forceFetch || (!enabledKinds.isEmpty && (staleCache || enabledKinds.contains {
            !FileManager.default.fileExists(atPath: ShieldLists.cacheFile(for: $0).path)
        }))
        listUpdating = true
        listStatus = (hasCachedLists && !forceFetch) ? "Loading cached filters…" : "Updating filter lists…"

        filterTask = Task { [weak self] in
            // WebKit store operations finish even after cancellation. Wait for
            // the old task so its cache pruning cannot race the new lookup.
            await previous?.value
            guard let self, !Task.isCancelled else { return }

            // Activate existing disk-cached lists (or empty/custom rules when no
            // download is needed) immediately so page loads never stall on
            // multi-megabyte filter downloads at launch.
            let hasCustom = !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !forceFetch && (hasCachedLists || hasCustom || !shouldFetch) {
                await self.activateCachedLists(enabledKinds, custom: custom)
            }

            guard shouldFetch, !Task.isCancelled else { return }

            if forceFetch {
                self.listUpdating = true
                self.listStatus = "Updating filter lists…"
            }
            let updated = await ShieldLists.fetchEnabled(enabledKinds)
            guard !Task.isCancelled else { return }
            if updated {
                let now = Date()
                Store.settings.set(now, forKey: "shield.lists.updatedAt")
                self.lastUpdated = now
            }
            if updated || !hasCachedLists || forceFetch {
                await self.activateCachedLists(enabledKinds, custom: custom)
            }
        }
    }

    private func enabledListKinds(from prefs: Preferences) -> [ShieldListKind] {
        var kinds: [ShieldListKind] = []
        if prefs.shieldListUBlock { kinds.append(.ublockFilters) }
        if prefs.shieldListEasyList { kinds.append(.easyList) }
        if prefs.shieldListEasyPrivacy { kinds.append(.easyPrivacy) }
        if prefs.shieldListPeterLowe { kinds.append(.peterLowe) }
        if prefs.shieldListAnnoyances { kinds.append(.annoyances) }
        return kinds
    }

    private func activateCachedLists(_ kinds: [ShieldListKind], custom: String) async {
        guard let store else {
            listUpdating = false
            return
        }
        let input = await Task.detached(priority: .utility) {
            ShieldLists.cachedInput(kinds, custom: custom)
        }.value
        guard !Task.isCancelled else { return }

        if let manifest = ShieldLists.packManifest(for: input.fingerprint) {
            var cached: [WKContentRuleList] = []
            for pack in manifest.packs {
                guard !Task.isCancelled else { return }
                guard let list = try? await store.contentRuleList(forIdentifier: pack.identifier) else { break }
                cached.append(list)
            }
            guard !Task.isCancelled else { return }
            if cached.count == manifest.packs.count {
                showExtraLists(cached, count: manifest.packs.reduce(0) { $0 + $1.count }, custom: custom)
                return
            }
        }

        let output = await Task.detached(priority: .utility) { input.compile() }.value
        guard !Task.isCancelled else { return }
        var lists: [WKContentRuleList] = []
        var packs: [ShieldLists.PackManifest.Pack] = []
        var complete = true
        for chunk in output.chunks {
            let loaded = await ShieldLists.compileResilient(chunk, store: store)
            guard !Task.isCancelled else { return }
            complete = complete && loaded.count == 1 && loaded.first?.0.identifier == chunk.identifier
            for (list, count) in loaded {
                lists.append(list)
                packs.append(.init(identifier: list.identifier, count: count))
            }
        }
        if complete {
            ShieldLists.savePackManifest(.init(fingerprint: input.fingerprint, packs: packs))
        }
        showExtraLists(lists, count: packs.reduce(0) { $0 + $1.count }, custom: custom)

        let keepIDs = Set(packs.map(\.identifier))
        let identifiers = await store.availableIdentifiers() ?? []
        for old in identifiers where old.hasPrefix(ShieldLists.cachePrefix) && !keepIDs.contains(old) {
            guard !Task.isCancelled else { return }
            try? await store.removeContentRuleList(forIdentifier: old)
        }
    }

    private func showExtraLists(_ lists: [WKContentRuleList], count: Int, custom: String) {
        extraLists = lists
        extraRuleCount = count
        listUpdating = false
        if lists.isEmpty {
            listStatus = custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Core shield active"
                : "No valid custom rules"
        } else {
            listStatus = "\(lists.count) filter \(lists.count == 1 ? "pack" : "packs") active"
        }
        onListsChanged?()
    }

    /// Every tab asks for it; whoever asks before it is ready is remembered.
    func protect(_ controller: WKUserContentController) {
        if list != nil {
            if enabled { set(controller, on: true, again: true) }
        } else {
            waiting.append(controller)
        }
    }

    /// Switched on or off, or lists updated, for every page that is already open.
    func apply(to controllers: [WKUserContentController]) {
        guard list != nil else { return }
        for controller in controllers { set(controller, on: enabled, again: true) }
    }
}
