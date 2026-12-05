import CryptoKit
import WebKit

// The ad blocker. The built-in list is prepared at launch. Tabs can also
// have a second list with the rules their user added in Settings.
//
// A content rule list is enforced inside WebKit's networking, before a request
// is made and before a stylesheet is applied, so this costs nothing at run time
// in the way a JavaScript blocker does.

@MainActor
final class Shield: ObservableObject {
    static let shared = Shield()

    private let store: WKContentRuleListStore?
    private let settings: UserDefaults

    convenience init() {
        self.init(store: WKContentRuleListStore.default())
    }

    init(store: WKContentRuleListStore?, settings: UserDefaults = Store.settings) {
        self.store = store
        self.settings = settings
        paused = Set(settings.stringArray(forKey: "shield.paused") ?? [])
    }

    private(set) var list: WKContentRuleList?
    private var customLists: [WKContentRuleList] = []
    private var preparing = false
    private var restoringCustomFilters = false

    // The list is prepared in the background at launch, and a page that
    // starts loading before it is ready makes its first requests without
    // it: the controller gets the list a moment later, after the ad and
    // tracker requests have gone. The tab restored in front started loading
    // 50–150 ms before the list was ready. So the first loads wait for it,
    // at most a second, once per launch: after that nothing waits, even on
    // Try again in Settings.
    private var held: [() -> Void] = []
    private var settled = false

    /// Runs `load` now, or, while the core list is being prepared, once it is
    /// ready, compiling it failed, or a second has passed.
    func whenReady(_ load: @escaping () -> Void) {
        guard !settled, enabled, preparing || restoringCustomFilters else { return load() }
        if held.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { self?.release() }
            }
        }
        held.append(load)
    }

    func setRestoringCustomFilters(_ restoring: Bool) {
        guard restoring != restoringCustomFilters else { return }
        restoringCustomFilters = restoring
        releaseIfReady()
    }

    private func releaseIfReady() {
        if !preparing && !restoringCustomFilters { release() }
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

    /// Sites it is off for — the ones it broke. A checkout that never
    /// finishes, a video that never starts: switching off here, for this site,
    /// beats switching off everywhere and forgetting to switch back.
    @Published private(set) var paused: Set<String>

    static func normalizedHost(_ text: String) -> String? {
        SiteAccess.host(from: text)
    }

    func isPaused(on host: String?) -> Bool {
        guard let host else { return false }
        return paused.contains { Self.matches($0, host: host) }
    }

    private static func matches(_ site: String, host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host == site { return true }
        // Single-label hosts can be paused exactly, never as a suffix.
        return site.contains(".") && host.hasSuffix("." + site)
    }

    func pause(_ host: String, _ off: Bool) {
        var sites = paused
        if off { sites.insert(host) } else { sites.remove(host) }
        savePaused(sites)
    }

    func resumeBlocking(on host: String) {
        savePaused(paused.filter { !Self.matches($0, host: host) })
    }

    private func savePaused(_ sites: Set<String>) {
        guard sites != paused else { return }
        paused = sites
        settings.set(sites.sorted(), forKey: "shield.paused")
        apply()
    }

    private final class Page {
        var host: String?
        var builtIn: WKContentRuleList?
        var custom: [WKContentRuleList] = []
    }

    private let pages = NSMapTable<WKUserContentController, Page>.weakToStrongObjects()

    /// The tab keeps the host of the last main-frame navigation decision, even
    /// when a rule list is still compiling or its current URL hasn't changed.
    func tune(_ controller: WKUserContentController, for host: String?) {
        let page = pages.object(forKey: controller) ?? Page()
        page.host = host
        pages.setObject(page, forKey: controller)
        set(controller, page: page, on: enabled && !isPaused(on: host))
    }

    private func set(_ controller: WKUserContentController, page: Page, on: Bool) {
        let builtIn = on ? list : nil
        let custom = on ? customLists : []
        if page.builtIn !== builtIn {
            if let old = page.builtIn { controller.remove(old) }
            if let builtIn { controller.add(builtIn) }
            page.builtIn = builtIn
        }
        if !page.custom.elementsEqual(custom, by: { $0 === $1 }) {
            page.custom.forEach { controller.remove($0) }
            custom.forEach { controller.add($0) }
            page.custom = custom
        }
    }

    func setCustomList(_ lists: [WKContentRuleList]) {
        guard !customLists.elementsEqual(lists, by: { $0 === $1 }) else { return }
        customLists = lists
        apply()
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
        // RaiPlay's display and video ads (ad.sxp.smartclip.net, drawn in
        // its s7p_ frames) and Nielsen's audience measurement: a
        // whole-domain block in EasyList and EasyPrivacy respectively.
        "smartclip.net", "imrworldwide.com",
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
        // SoundCloud's audio ads and banner boxes (see SoundCloudAds.swift).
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
                                self.releaseIfReady()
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
        // Tabs that opened while this was still preparing get it now.
        apply()
        releaseIfReady()
        // Leave other users of WebKit's store alone, including extensions.
        store.getAvailableContentRuleListIdentifiers { identifiers in
            for old in identifiers ?? [] where old != identifier
                && !old.hasPrefix(CustomFilters.identifierPrefix)
                && (old == "office-shield" || old.hasPrefix("office-shield-")) {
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

    /// Register new tabs even if neither list is ready yet.
    func protect(_ controller: WKUserContentController) {
        tune(controller, for: pages.object(forKey: controller)?.host)
    }

    /// Reuse each controller's main-frame host across all windows and spaces.
    func apply() {
        for controller in pages.keyEnumerator().allObjects.compactMap({ $0 as? WKUserContentController }) {
            guard let page = pages.object(forKey: controller) else { continue }
            set(controller, page: page, on: enabled && !isPaused(on: page.host))
        }
    }
}
