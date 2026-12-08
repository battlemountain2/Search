import CryptoKit
import Foundation
import WebKit

// Filter list manager and ABP/uBO -> WKContentRuleList compiler for Shield.
//
// Compiles standard EasyList / EasyPrivacy / uBlock Origin / Peter Lowe /
// Custom filter syntax into WebKit Content Blocker JSON chunks (<= 45,000
// rules each, well under WebKit's 150k cap) and caches both the raw lists
// on disk and the compiled bytecode in WKContentRuleListStore.

enum ShieldListKind: String, CaseIterable, Identifiable, Sendable {
    case ublockFilters = "ublock"
    case easyList = "easylist"
    case easyPrivacy = "easyprivacy"
    case peterLowe = "peterlowe"
    case annoyances = "annoyances"

    var id: String { rawValue }
    var defaultsKey: String { "shield.lists.\(rawValue)" }

    var title: String {
        switch self {
        case .ublockFilters: return "uBlock Origin Filters"
        case .easyList: return "EasyList (Ads)"
        case .easyPrivacy: return "EasyPrivacy (Trackers)"
        case .peterLowe: return "Peter Lowe's Ad & Tracking List"
        case .annoyances: return "uBO Cookie & Annoyance Filters"
        }
    }

    var urls: [URL] {
        switch self {
        case .ublockFilters:
            return [URL(string: "https://ublockorigin.github.io/uAssets/filters/filters.txt")!]
        case .easyList:
            return [URL(string: "https://easylist.to/easylist/easylist.txt")!]
        case .easyPrivacy:
            return [URL(string: "https://easylist.to/easylist/easyprivacy.txt")!]
        case .peterLowe:
            return [URL(string: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=0")!]
        case .annoyances:
            return [
                URL(string: "https://ublockorigin.github.io/uAssets/filters/annoyances-cookies.txt")!,
                URL(string: "https://ublockorigin.github.io/uAssets/filters/annoyances-others.txt")!,
            ]
        }
    }
}

enum ShieldLists {
    static let cachePrefix = "office-shield-ext-"
    static let maxRulesPerChunk = 45_000
    static let maxRegexLength = 240
    static let cssBatchSize = 100
    static let maxGenericSelectors = 600
    static let refreshInterval: TimeInterval = 60 * 60 * 24

    static var cacheFolder: URL {
        Store.folder.appendingPathComponent("ShieldLists", isDirectory: true)
    }

    static func cacheFile(for kind: ShieldListKind, in folder: URL = cacheFolder) -> URL {
        folder.appendingPathComponent("\(kind.rawValue).txt")
    }

    static func saveCached(_ text: String, for kind: ShieldListKind, in folder: URL = cacheFolder) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? text.write(to: cacheFile(for: kind, in: folder), atomically: true, encoding: .utf8)
    }

    struct PackManifest: Codable, Sendable {
        struct Pack: Codable, Sendable {
            let identifier: String
            let count: Int
        }

        let fingerprint: String
        let packs: [Pack]
    }

    struct CachedInput: Sendable {
        let fingerprint: String
        let lists: [Data]
        let custom: String

        func compile() -> CompiledOutput {
            ShieldLists.compile(texts: lists.compactMap { String(data: $0, encoding: .utf8) }, customText: custom)
        }
    }

    // Bump this version when the compiler changes its rule output.
    private static let compilerVersion = "1"

    static func cachedInput(_ kinds: [ShieldListKind], custom: String, in folder: URL = cacheFolder) -> CachedInput {
        var fields = [compilerVersion]
        var lists: [Data] = []
        for kind in kinds {
            let data = try? Data(contentsOf: cacheFile(for: kind, in: folder))
            let digest = data.map { hexDigest($0) } ?? "missing"
            fields.append("\(kind.rawValue):\(digest)")
            if let data { lists.append(data) }
        }
        fields.append(hexDigest(Data(custom.utf8)))
        return CachedInput(fingerprint: hexDigest(Data(fields.joined(separator: "\n").utf8)), lists: lists, custom: custom)
    }

    private static func hexDigest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func packManifestFile(in folder: URL) -> URL {
        folder.appendingPathComponent(cachePrefix + "manifest.json")
    }

    static func packManifest(for fingerprint: String, in folder: URL = cacheFolder) -> PackManifest? {
        guard let data = try? Data(contentsOf: packManifestFile(in: folder)),
              let manifest = try? JSONDecoder().decode(PackManifest.self, from: data),
              manifest.fingerprint == fingerprint,
              manifest.packs.allSatisfy({ $0.identifier.hasPrefix(cachePrefix) && $0.count > 0 }) else { return nil }
        return manifest
    }

    static func savePackManifest(_ manifest: PackManifest, in folder: URL = cacheFolder) {
        guard let data = try? JSONEncoder().encode(manifest) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: packManifestFile(in: folder), options: .atomic)
    }

    static func removePackManifest(in folder: URL = cacheFolder) {
        try? FileManager.default.removeItem(at: packManifestFile(in: folder))
    }

    struct FetchOutcome: Sendable {
        let succeeded: [ShieldListKind]
        let failed: [ShieldListKind]
        var anyUpdated: Bool { !succeeded.isEmpty }
    }

    /// Downloads all enabled filter lists concurrently in the background and saves them to disk.
    static func fetchEnabled(_ kinds: [ShieldListKind]) async -> Bool {
        await fetchKinds(kinds).anyUpdated
    }

    static func fetchKinds(
        _ kinds: [ShieldListKind],
        in folder: URL = cacheFolder,
        fetch: (@Sendable (URL) async throws -> Data)? = nil
    ) async -> FetchOutcome {
        guard !kinds.isEmpty else { return FetchOutcome(succeeded: [], failed: []) }
        let session: URLSession?
        if fetch == nil {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10
            config.timeoutIntervalForResource = 25
            ProxyNetwork.stamp(config)
            session = URLSession(configuration: config)
        } else {
            session = nil
        }
        defer { session?.finishTasksAndInvalidate() }

        return await withTaskGroup(of: (ShieldListKind, Bool).self) { group in
            for kind in kinds {
                group.addTask {
                    var combined: [String] = []
                    for url in kind.urls {
                        if Task.isCancelled { return (kind, false) }
                        let data: Data
                        if let fetch {
                            guard let fetched = try? await fetch(url) else { continue }
                            data = fetched
                        } else if let session {
                            var request = URLRequest(url: url)
                            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                            guard let (fetched, response) = try? await session.data(for: request),
                                  let http = response as? HTTPURLResponse,
                                  (200..<300).contains(http.statusCode) else { continue }
                            data = fetched
                        } else {
                            continue
                        }
                        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                            combined.append(text)
                        }
                    }
                    guard !Task.isCancelled, combined.count == kind.urls.count else { return (kind, false) }
                    saveCached(combined.joined(separator: "\n"), for: kind, in: folder)
                    return (kind, true)
                }
            }

            var succeeded: [ShieldListKind] = []
            var failed: [ShieldListKind] = []
            for await (kind, updated) in group {
                if updated { succeeded.append(kind) } else { failed.append(kind) }
            }
            return FetchOutcome(succeeded: succeeded, failed: failed)
        }
    }

    // MARK: - ABP / uBO Compiler

    struct Chunk: Sendable {
        let identifier: String
        let json: String
        let count: Int

        init?(rules: [[String: Any]]) {
            guard !rules.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys]),
                  let json = String(data: data, encoding: .utf8) else { return nil }
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            self.identifier = ShieldLists.cachePrefix + hash
            self.json = json
            self.count = rules.count
        }
    }

    struct CompiledOutput: Sendable {
        let chunks: [Chunk]
        let totalRules: Int
    }

    /// Compiles raw ABP/uBO filter texts into WebKit Content Blocker JSON chunks.
    /// Designed to run off the main thread.
    static func compile(texts: [String], customText: String) -> CompiledOutput {
        var badfilterKeys = Set<String>()
        var blockEntries: [(key: String, rule: [String: Any])] = []
        var exceptionRules: [[String: Any]] = []
        var genericSelectors: [String] = []
        var seenGenericSelectors = Set<String>()
        var siteCSS: [String: [String]] = [:]
        var seenRules = Set<String>()

        let allTexts = texts + (customText.isEmpty ? [] : [customText])
        for text in allTexts {
            text.enumerateLines { rawLine, _ in
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty,
                      !line.hasPrefix("!"),
                      !line.hasPrefix("[") else { return }

                // Cosmetic / scriptlet / extended lines.
                if let hashRange = findCosmeticSeparator(in: line) {
                    let separator = String(line[hashRange])
                    // Only standard `##` hiding is compiled into WKContentRuleList.
                    guard separator == "##" else { return }
                    let domainsPart = String(line[..<hashRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let selector = String(line[hashRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    guard isSafeCSSSelector(selector) else { return }

                    if domainsPart.isEmpty {
                        if genericSelectors.count < maxGenericSelectors,
                           isFastGenericSelector(selector),
                           seenGenericSelectors.insert(selector).inserted {
                            genericSelectors.append(selector)
                        }
                    } else if let domainCondition = parseCosmeticDomains(domainsPart) {
                        let key = domainCondition.key
                        siteCSS[key, default: []].append(selector)
                    }
                    return
                }

                // Track $badfilter cancellations so disabled rules are removed.
                if line.contains("badfilter"), let stripped = stripBadfilterOption(from: line) {
                    if let canceled = compileNetworkRule(stripped, isException: false) {
                        badfilterKeys.insert(canceled.dedupKey)
                    }
                    return
                }

                // Network rule or exception.
                let isException = line.hasPrefix("@@")
                let ruleBody = isException ? String(line.dropFirst(2)) : line
                guard let compiled = compileNetworkRule(ruleBody, isException: isException) else { return }

                let dedupKey = compiled.dedupKey
                guard seenRules.insert(dedupKey).inserted else { return }
                if isException {
                    exceptionRules.append(compiled.rule)
                } else {
                    blockEntries.append((dedupKey, compiled.rule))
                }
            }
        }

        let blockRules = blockEntries
            .filter { !badfilterKeys.contains($0.key) }
            .map(\.rule)

        // Batch generic CSS selectors into compact css-display-none rules.
        var cssRules: [[String: Any]] = []
        for start in stride(from: 0, to: genericSelectors.count, by: cssBatchSize) {
            let end = min(start + cssBatchSize, genericSelectors.count)
            let joined = genericSelectors[start..<end].joined(separator: ", ")
            cssRules.append([
                "trigger": ["url-filter": ".*"],
                "action": ["type": "css-display-none", "selector": joined],
            ])
        }

        // Batch per-site CSS selectors by normalized domain-condition key.
        for (domainKey, selectors) in siteCSS {
            let parts = domainKey.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let field = parts[0] // "if-domain" or "unless-domain"
            let domains = parts[1].split(separator: ",").map(String.init)
            guard !domains.isEmpty else { continue }

            var unique: [String] = []
            var seen = Set<String>()
            for sel in selectors where seen.insert(sel).inserted {
                unique.append(sel)
            }
            for start in stride(from: 0, to: unique.count, by: cssBatchSize) {
                let end = min(start + cssBatchSize, unique.count)
                cssRules.append([
                    "trigger": ["url-filter": ".*", field: domains],
                    "action": ["type": "css-display-none", "selector": unique[start..<end].joined(separator: ", ")],
                ])
            }
        }

        // WebKit applies ignore-previous-rules only to rules preceding it in the same list.
        // Put block + CSS rules first, then chunk; keep exceptions inside the chunk (or trailing
        // in each chunk if there are many) so exceptions take effect.
        let combined = blockRules + cssRules
        guard !combined.isEmpty || !exceptionRules.isEmpty else {
            return CompiledOutput(chunks: [], totalRules: 0)
        }

        // Reserve room for exception rules at the end of chunks so exceptions apply cleanly.
        let cappedExceptions = Array(exceptionRules.prefix(15_000))
        let bodyBudget = max(1_000, maxRulesPerChunk - cappedExceptions.count)

        var chunks: [Chunk] = []
        var total = 0
        let slices: [ArraySlice<[String: Any]>] = combined.isEmpty
            ? [[]]
            : stride(from: 0, to: combined.count, by: bodyBudget).map { start in
                combined[start..<min(start + bodyBudget, combined.count)]
            }

        for slice in slices {
            guard let chunk = Chunk(rules: Array(slice) + cappedExceptions) else { continue }
            chunks.append(chunk)
            total += slice.count
        }
        total += cappedExceptions.count
        return CompiledOutput(chunks: chunks, totalRules: total)
    }

    /// If a chunk fails, split only the blocking and hiding rules. Every
    /// resulting list needs the same trailing exceptions to keep them in scope.
    @MainActor
    static func compileResilient(_ chunk: Chunk, store: WKContentRuleListStore) async -> [(WKContentRuleList, Int)] {
        if let list = await lookupOrCompile(chunk, store: store) { return [(list, chunk.count)] }
        guard !Task.isCancelled,
              let rules = (try? JSONSerialization.jsonObject(with: Data(chunk.json.utf8))) as? [[String: Any]]
        else { return [] }

        let boundary = rules.firstIndex { ($0["action"] as? [String: String])?["type"] == "ignore-previous-rules" }
            ?? rules.endIndex
        let body = rules[..<boundary]
        guard body.count > 1 else { return [] }
        let exceptions = rules[boundary...]
        if let exceptionChunk = Chunk(rules: Array(exceptions)),
           await lookupOrCompile(exceptionChunk, store: store) == nil {
            // A rejected exception could make a site unusable if its blocks
            // were installed anyway. Leave this chunk inactive.
            return []
        }
        return await splitBody(body, exceptions: exceptions, store: store)
    }

    @MainActor
    private static func splitBody(_ body: ArraySlice<[String: Any]>, exceptions: ArraySlice<[String: Any]>, store: WKContentRuleListStore) async -> [(WKContentRuleList, Int)] {
        let midpoint = body.startIndex + body.count / 2
        var result: [(WKContentRuleList, Int)] = []
        for half in [body[..<midpoint], body[midpoint...]] {
            guard !Task.isCancelled else { return [] }
            guard let chunk = Chunk(rules: Array(half) + exceptions) else { continue }
            if let list = await lookupOrCompile(chunk, store: store) {
                result.append((list, chunk.count))
            } else if half.count > 1 {
                result += await splitBody(half, exceptions: exceptions, store: store)
            }
        }
        return Task.isCancelled ? [] : result
    }

    @MainActor
    private static func lookupOrCompile(_ chunk: Chunk, store: WKContentRuleListStore) async -> WKContentRuleList? {
        guard !Task.isCancelled else { return nil }
        if let cached = try? await store.contentRuleList(forIdentifier: chunk.identifier) {
            return Task.isCancelled ? nil : cached
        }
        guard !Task.isCancelled else { return nil }
        let list = try? await store.compileContentRuleList(forIdentifier: chunk.identifier, encodedContentRuleList: chunk.json)
        return Task.isCancelled ? nil : list
    }

    // MARK: - Parsing Helpers

    private static func findCosmeticSeparator(in line: String) -> Range<String.Index>? {
        for sep in ["#?#", "#$#", "#@#", "##"] {
            if let r = line.range(of: sep) {
                // Ensure the prefix before separator isn't a URL fragment (#anchor).
                let prefix = line[..<r.lowerBound]
                if !prefix.contains("/") && !prefix.contains("://") {
                    return r
                }
            }
        }
        return nil
    }

    private static func isSafeCSSSelector(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 300, s.allSatisfy(\.isASCII) else { return false }
        // Exclude uBO procedural / scriptlet / CSS-injection extensions.
        let unsupported = [
            "+js(", ":has-text(", ":matches-css", ":matches-path(", ":xpath(",
            ":upward(", ":remove(", ":style(", ":-abp-", ":watch-attr(",
            ":min-text-length(", ":nth-ancestor(", "^script:",
        ]
        let lower = s.lowercased()
        if unsupported.contains(where: { lower.contains($0) }) { return false }
        if lower.hasPrefix("^") { return false }
        // Reject unbalanced quotes/brackets/parens so one bad selector can't break a batch.
        var parens = 0
        var brackets = 0
        var inSingle = false
        var inDouble = false
        var prev: Character = "\0"
        for ch in s {
            if ch == "'" && !inDouble && prev != "\\" { inSingle.toggle() }
            else if ch == "\"" && !inSingle && prev != "\\" { inDouble.toggle() }
            else if !inSingle && !inDouble {
                if ch == "(" { parens += 1 }
                else if ch == ")" { parens -= 1; if parens < 0 { return false } }
                else if ch == "[" { brackets += 1 }
                else if ch == "]" { brackets -= 1; if brackets < 0 { return false } }
            }
            prev = ch
        }
        return parens == 0 && brackets == 0 && !inSingle && !inDouble
    }

    /// Generic CSS rules apply to every frame of every website, so keep them
    /// restricted to fast, simple selectors without deep combinators/pseudo-selectors.
    private static func isFastGenericSelector(_ s: String) -> Bool {
        guard s.count <= 80 else { return false }
        return !s.contains(":has(") && !s.contains(":not(") && !s.contains(":nth-")
            && !s.contains(">") && !s.contains("+") && !s.contains("~")
    }

    private static func stripBadfilterOption(from line: String) -> String? {
        guard !line.hasPrefix("@@"), let dollar = line.lastIndex(of: "$") else { return nil }
        let pattern = String(line[..<dollar])
        let opts = line[line.index(after: dollar)...]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.lowercased() != "badfilter" }
        return opts.isEmpty ? pattern : "\(pattern)$\(opts.joined(separator: ","))"
    }

    private static func parseCosmeticDomains(_ raw: String) -> (key: String, domains: [String])? {
        let items = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard !items.isEmpty else { return nil }
        var include: [String] = []
        var exclude: [String] = []
        for item in items {
            let neg = item.hasPrefix("~")
            let domain = neg ? String(item.dropFirst()) : item
            guard isValidWebKitDomain(domain) else { return nil }
            if neg { exclude.append("*" + domain) } else { include.append("*" + domain) }
        }
        if !include.isEmpty && !exclude.isEmpty { return nil }
        if !include.isEmpty {
            let sorted = include.sorted()
            return ("if-domain|" + sorted.joined(separator: ","), sorted)
        }
        let sorted = exclude.sorted()
        return ("unless-domain|" + sorted.joined(separator: ","), sorted)
    }

    private struct CompiledNetworkRule {
        let rule: [String: Any]
        let dedupKey: String
    }

    private static func compileNetworkRule(_ body: String, isException: Bool) -> CompiledNetworkRule? {
        guard body.allSatisfy(\.isASCII), !body.isEmpty else { return nil }

        // Split $options from pattern (ignore regex literals `/.../flags` with $ inside).
        let isRegexLiteral = body.hasPrefix("/") && body.dropFirst().contains("/")
        var pattern = body
        var optionsPart = ""

        if !isRegexLiteral, let dollar = body.lastIndex(of: "$") {
            pattern = String(body[..<dollar])
            optionsPart = String(body[body.index(after: dollar)...])
        }

        // Skip raw regex filters (ABP `/regex/` rules often use lookaheads WebKit rejects).
        if pattern.hasPrefix("/") && pattern.hasSuffix("/") && pattern.count > 2 {
            return nil
        }

        guard let urlFilter = abpPatternToWebKitRegex(pattern),
              urlFilter.count <= maxRegexLength else { return nil }

        var trigger: [String: Any] = ["url-filter": urlFilter]
        var dedupParts = [isException ? "allow" : "block", urlFilter]

        if !optionsPart.isEmpty {
            let opts = optionsPart.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            var resourceTypes: [String] = []
            var loadType: String?
            var includeDomains: [String] = []
            var excludeDomains: [String] = []
            var isDocumentAllowlist = false

            for opt in opts where !opt.isEmpty {
                // Skip rules relying on Chromium-only / uBO-only actions.
                if opt.hasPrefix("redirect=") || opt.hasPrefix("redirect-rule=") ||
                   opt.hasPrefix("csp=") || opt.hasPrefix("removeparam=") ||
                   opt.hasPrefix("header=") || opt.hasPrefix("replace=") ||
                   opt == "badfilter" || opt == "generichide" || opt == "elemhide" ||
                   opt == "specifichide" || opt == "ghide" || opt == "ehide" ||
                   opt == "shide" || opt == "all" || opt == "popup" {
                    return nil
                }

                if opt == "third-party" || opt == "3p" {
                    loadType = "third-party"
                } else if opt == "~third-party" || opt == "first-party" || opt == "1p" || opt == "~3p" {
                    loadType = "first-party"
                } else if opt == "match-case" {
                    trigger["url-filter-is-case-sensitive"] = true
                } else if opt == "important" {
                    continue
                } else if isException && (opt == "document" || opt == "doc") {
                    isDocumentAllowlist = true
                } else if opt.hasPrefix("domain=") {
                    let list = opt.dropFirst("domain=".count).split(separator: "|")
                    for rawDom in list {
                        let dStr = String(rawDom)
                        let neg = dStr.hasPrefix("~")
                        let dom = neg ? String(dStr.dropFirst()) : dStr
                        guard isValidWebKitDomain(dom) else { return nil }
                        if neg { excludeDomains.append("*" + dom) } else { includeDomains.append("*" + dom) }
                    }
                } else if let mapped = mapResourceType(opt) {
                    if !resourceTypes.contains(mapped) { resourceTypes.append(mapped) }
                } else if opt.hasPrefix("~") {
                    // Skip negated resource types in WebKit (too complex for single-rule mapping).
                    return nil
                } else {
                    // Unknown option — skip safely rather than over-blocking.
                    return nil
                }
            }

            if isDocumentAllowlist, includeDomains.isEmpty, excludeDomains.isEmpty,
               let docDomain = extractDocumentDomain(from: pattern) {
                includeDomains.append("*" + docDomain)
                trigger["url-filter"] = "^https?://"
                dedupParts = ["allow-doc", docDomain]
            }
            if !isException && resourceTypes.contains("document") && loadType == nil {
                // Scope subframe rules to third-party loads so same-origin auth/embed frames never stall.
                loadType = "third-party"
            }

            if !includeDomains.isEmpty && !excludeDomains.isEmpty { return nil }
            if !includeDomains.isEmpty {
                let sorted = includeDomains.sorted()
                trigger["if-domain"] = sorted
                dedupParts.append("if:" + sorted.joined(separator: ","))
            } else if !excludeDomains.isEmpty {
                let sorted = excludeDomains.sorted()
                trigger["unless-domain"] = sorted
                dedupParts.append("un:" + sorted.joined(separator: ","))
            }
            if let loadType {
                trigger["load-type"] = [loadType]
                dedupParts.append("lt:" + loadType)
            }
            if !resourceTypes.isEmpty {
                let sorted = resourceTypes.sorted()
                trigger["resource-type"] = sorted
                dedupParts.append("rt:" + sorted.joined(separator: ","))
            }
        }

        let action: [String: Any] = ["type": isException ? "ignore-previous-rules" : "block"]
        return CompiledNetworkRule(
            rule: ["trigger": trigger, "action": action],
            dedupKey: dedupParts.joined(separator: "|")
        )
    }

    private static func extractDocumentDomain(from pattern: String) -> String? {
        var s = pattern.trimmingCharacters(in: .whitespaces).lowercased()
        for prefix in ["||", "|https://", "|http://", "https://", "http://", "*://"] {
            if s.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count))
                break
            }
        }
        if s.hasPrefix("*.") { s = String(s.dropFirst(2)) }
        if s.hasSuffix("^") || s.hasSuffix("/") { s = String(s.dropLast()) }
        guard isValidWebKitDomain(s) else { return nil }
        return s
    }

    private static func mapResourceType(_ opt: String) -> String? {
        switch opt {
        case "script": return "script"
        case "image": return "image"
        case "stylesheet", "css": return "style-sheet"
        case "font": return "font"
        case "media": return "media"
        case "xmlhttprequest", "xhr", "fetch", "other", "websocket": return "raw"
        case "subdocument", "frame": return "document"
        case "ping", "beacon": return "ping"
        default: return nil
        }
    }

    private static func isValidWebKitDomain(_ domain: String) -> Bool {
        guard !domain.isEmpty, domain.count <= 120, domain.allSatisfy(\.isASCII) else { return false }
        guard !domain.contains("*"), !domain.contains("/"), !domain.contains(" ") else { return false }
        return domain.contains(".")
    }

    private static func abpPatternToWebKitRegex(_ raw: String) -> String? {
        var s = raw
        if s.isEmpty || s == "*" || s == "||" || s == "|" { return nil }

        // Trim trailing wildcard.
        while s.hasSuffix("*") { s.removeLast() }
        if s.isEmpty { return nil }

        var prefix = ""
        var isHostAnchor = false
        if s.hasPrefix("||") {
            s = String(s.dropFirst(2))
            guard !s.isEmpty else { return nil }
            prefix = "^https?://([^/]+\\.)?"
            isHostAnchor = true
        } else if s.hasPrefix("|") {
            s = String(s.dropFirst())
            guard !s.isEmpty else { return nil }
            prefix = "^"
        } else {
            while s.hasPrefix("*") { s = String(s.dropFirst()) }
            guard !s.contains("*"),
                  s.count >= 8 || (s.count >= 6 && (s.hasPrefix("/") || s.hasPrefix("."))) else { return nil }
            prefix = "^https?://.*"
        }

        var anchoredEnd = false
        if s.hasSuffix("|") {
            s.removeLast()
            anchoredEnd = true
        }
        guard !s.isEmpty else { return nil }

        // WebKit Content Blocker regexes do NOT support `|` disjunctions.
        // Handle `||host^` cleanly with `[:/]`, `^` mid-pattern with `[:/?#&=]`,
        // and omit trailing `^` on paths (so `/ads^` matches `/ads` and `/ads?x=1`).
        if isHostAnchor && s.hasSuffix("^") && s.dropLast().allSatisfy({ $0 != "/" && $0 != "*" && $0 != "^" }) {
            let host = String(s.dropLast())
            let escapedHost = escapeRegex(host)
            let full = prefix + escapedHost + "[:/]"
            guard (try? NSRegularExpression(pattern: full)) != nil else { return nil }
            return full
        }

        if s.hasSuffix("^") {
            s.removeLast()
        }
        guard !s.isEmpty else { return nil }

        // Escape regex metacharacters except ABP `*` and `^`.
        var body = ""
        let special: Set<Character> = [".", "+", "?", "(", ")", "[", "]", "{", "}", "\\", "$", "|"]
        for (idx, ch) in s.enumerated() {
            if ch == "*" {
                body += ".*"
            } else if ch == "^" {
                if isHostAnchor && !s[..<s.index(s.startIndex, offsetBy: idx)].contains("/") {
                    body += "[:/]"
                } else {
                    body += "[:/?#&=]"
                }
            } else if special.contains(ch) {
                body.append("\\")
                body.append(ch)
            } else {
                body.append(ch)
            }
        }
        if anchoredEnd { body += "$" }
        let full = prefix + body
        guard (try? NSRegularExpression(pattern: full)) != nil else { return nil }
        return full
    }

    private static func escapeRegex(_ s: String) -> String {
        let special: Set<Character> = [".", "+", "?", "(", ")", "[", "]", "{", "}", "\\", "$", "|", "*"]
        var out = ""
        for ch in s {
            if special.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}
