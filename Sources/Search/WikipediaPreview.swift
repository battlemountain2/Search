import Foundation

enum WikipediaPreview {
    struct Match {
        let offer: Suggestion
        let thumbnail: Thumbnail?
    }

    struct Thumbnail {
        let url: URL
        let filename: String

        init?(_ raw: String) {
            let absolute = raw.hasPrefix("//") ? "https:" + raw : raw
            guard var parts = URLComponents(string: absolute), parts.scheme == "https",
                  let host = parts.host, ["upload.wikimedia.org", "thumb.wikimedia.org"].contains(host),
                  parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
            let path = parts.percentEncodedPath.split(separator: "/")
            guard path.count == 7, Array(path.prefix(3)) == ["wikipedia", "commons", "thumb"],
                  let filename = path[5].removingPercentEncoding, !filename.contains("/"),
                  !filename.contains(where: \.isNewline) else { return nil }
            parts.query = nil
            parts.fragment = nil
            guard let url = parts.url else { return nil }
            self.url = url
            self.filename = filename
        }
    }

    struct ImageCredit: Equatable {
        let bytes: Data
        let artist: String
        let license: String
        let licenseURL: URL?
        let source: URL
    }

    static func question(for typed: String) -> URL? {
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count >= 3, EngineSuggest.sendable(typed),
              !words.contains("/"), !words.contains("@"),
              words.contains(where: \.isLetter) else { return nil }

        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "en.wikipedia.org"
        endpoint.path = "/w/rest.php/v1/search/page"
        endpoint.queryItems = [URLQueryItem(name: "q", value: words), URLQueryItem(name: "limit", value: "3")]
        return endpoint.url
    }

    @MainActor private static var searchCache: [String: Match] = [:]
    @MainActor private static var imageCache: [URL: ImageCredit] = [:]
    @MainActor private static var summaryCache: [URL: SummaryDetails] = [:]

    struct SummaryDetails {
        let text: String
        let thumbnailURL: URL?
    }

    static func fetch(_ url: URL) async -> Match? {
        guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "q" })?.value else { return nil }
        let cacheKey = query.lowercased()
        if let cached = await MainActor.run(body: { searchCache[cacheKey] }) { return cached }
        guard let (data, _) = await get(url, accept: "application/json"),
              let match = parse(data, matching: query) else { return nil }
        await MainActor.run {
            if searchCache.count >= 64 { searchCache.removeAll() }
            searchCache[cacheKey] = match
        }
        return match
    }

    static func parse(_ data: Data, matching query: String) -> Match? {
        let words = tokens(query)
        guard !words.isEmpty,
              !words.contains(where: searchIntent.contains),
              let pages = (try? JSONDecoder().decode(Answer.self, from: data))?.pages,
              let page = pages.first(where: { $0.summary != nil }),
              let description = page.summary,
              !page.key.isEmpty, !page.title.isEmpty else { return nil }
        let title = tokens(page.title)
        let alias = page.matchedTitle.map(tokens)
        let normWords = normalizeNumerals(words)
        let normTitle = normalizeNumerals(title)
        let normAlias = alias.map(normalizeNumerals)
        let exact = normTitle == normWords || normAlias == normWords
        let prefix = prefixMatch(normWords, normTitle) || (normAlias.map { prefixMatch(normWords, $0) } ?? false)
        let singleToken = words.count == 1 && words[0].count >= 4 &&
            (normTitle.contains(normWords[0]) || normAlias?.contains(normWords[0]) == true) &&
            (normTitle.count == 1 || page.thumbnail != nil) &&
            !pages.contains { $0.key != page.key && $0.summary != nil && normalizeNumerals(tokens($0.title)) == normWords }
        let multiTopic = words.count >= 2 && {
            let titleSet = normTitle + (normAlias ?? [])
            let titleMatched = normWords.allSatisfy { w in
                guard w.count >= 2 else { return true }
                let singular = w.hasSuffix("s") && w.count > 3 ? String(w.dropLast()) : w
                return titleSet.contains { tok in tok == w || tok == singular || (w.count >= 3 && tok.hasPrefix(w)) }
            }
            if titleMatched { return true }
            guard page.thumbnail != nil else { return false }
            let context = titleSet + tokens(description) + (page.excerpt.map { tokens(stripHTML($0)) } ?? [])
            return normWords.allSatisfy { w in
                guard w.count >= 2 else { return true }
                let singular = w.hasSuffix("s") && w.count > 3 ? String(w.dropLast()) : w
                return context.contains { tok in tok == w || tok == singular || (w.count >= 3 && tok.hasPrefix(w)) }
            }
        }()
        guard exact || prefix || singleToken || multiTopic else { return nil }

        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard let key = page.key.addingPercentEncoding(withAllowedCharacters: allowed),
              key != ".", key != "..",
              let article = URL(string: "https://en.wikipedia.org/wiki/" + key) else { return nil }
        let offer = Suggestion(key: page.title, title: description, url: article, kind: .wikipedia)
        return Match(offer: offer, thumbnail: page.thumbnail.flatMap { Thumbnail($0.url) })
    }

    static func fetchImage(_ thumbnail: Thumbnail) async -> ImageCredit? {
        if let cached = await MainActor.run(body: { imageCache[thumbnail.url] }) { return cached }
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "commons.wikimedia.org"
        endpoint.path = "/w/api.php"
        endpoint.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "titles", value: "File:" + thumbnail.filename),
            URLQueryItem(name: "prop", value: "imageinfo"),
            URLQueryItem(name: "iiprop", value: "url|extmetadata"),
            URLQueryItem(name: "iiextmetadatafilter", value: "Artist|Attribution|LicenseShortName|LicenseUrl"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "formatversion", value: "2")
        ]
        guard let url = endpoint.url,
              let (data, _) = await get(url, accept: "application/json"),
              let info = (try? JSONDecoder().decode(CommonsAnswer.self, from: data))?.query.pages.first?.imageinfo?.first,
              info.descriptionurl.scheme == "https", info.descriptionurl.host == "commons.wikimedia.org",
              let license = info.extmetadata["LicenseShortName"]?.value else { return nil }
        let licenseURL = info.extmetadata["LicenseUrl"].flatMap { URL(string: $0.value) }
        let artist = (info.extmetadata["Attribution"] ?? info.extmetadata["Artist"])?.value ?? ""
        let credit = artist.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch license {
        case "Public domain", "CC0": break
        default:
            guard license.hasPrefix("CC BY ") || license.hasPrefix("CC BY-SA ") else { return nil }
            guard !credit.isEmpty,
                  licenseURL?.scheme == "https", licenseURL?.host == "creativecommons.org" else { return nil }
        }
        guard !Task.isCancelled,
              let (bytes, response) = await get(thumbnail.url, accept: "image/png,image/jpeg,image/webp"),
              ["image/png", "image/jpeg", "image/webp"].contains(response.mimeType ?? ""),
              bytes.count <= 256 * 1024 else { return nil }
        let creditResult = ImageCredit(bytes: bytes, artist: credit, license: license,
                                       licenseURL: licenseURL?.host == "creativecommons.org" ? licenseURL : nil,
                                       source: info.descriptionurl)
        await MainActor.run {
            if imageCache.count >= 48 { imageCache.removeAll() }
            imageCache[thumbnail.url] = creditResult
        }
        return creditResult
    }

    static func fetchSummary(for articleURL: URL) async -> String? {
        await fetchSummaryDetails(for: articleURL)?.text
    }

    static func fetchSummaryDetails(for articleURL: URL) async -> SummaryDetails? {
        if let cached = await MainActor.run(body: { summaryCache[articleURL] }) { return cached }
        guard articleURL.scheme == "https", articleURL.host == "en.wikipedia.org",
              articleURL.path.hasPrefix("/wiki/") else { return nil }
        let key = String(articleURL.path.dropFirst("/wiki/".count))
        guard !key.isEmpty, !key.contains("/"),
              let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/" + key),
              let (data, _) = await get(url, accept: "application/json"),
              let parsed = parseSummaryPayload(data) else { return nil }
        let extract = conciseExtract(parsed.extract)
        let text: String
        if let qid = parsed.qid, let facts = await fetchWikidataFacts(qid: qid), !facts.isEmpty {
            text = "\(facts) · \(extract)"
        } else {
            text = extract
        }
        let result = SummaryDetails(text: text, thumbnailURL: parsed.thumbnailURL)
        await MainActor.run {
            if summaryCache.count >= 64 { summaryCache.removeAll() }
            summaryCache[articleURL] = result
        }
        return result
    }

    static func parseSummaryPayload(_ data: Data) -> (extract: String, qid: String?, thumbnailURL: URL?)? {
        guard let summary = try? JSONDecoder().decode(SummaryAnswer.self, from: data),
              let raw = summary.extract?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return (raw, summary.wikibaseItem, summary.thumbnail?.source.flatMap(validatedWikimediaURL))
    }

    /// Downloads lead posters/artwork directly from `upload.wikimedia.org` returned by Wikipedia summary
    /// (for non-Commons event posters like UFC cards, movies, albums, and games).
    static func fetchArticleThumbnail(from thumbURL: URL, article: URL) async -> ImageCredit? {
        if let cached = await MainActor.run(body: { imageCache[thumbURL] }) { return cached }
        guard !Task.isCancelled,
              thumbURL.scheme == "https",
              let host = thumbURL.host,
              ["upload.wikimedia.org", "thumb.wikimedia.org"].contains(host),
              let (bytes, response) = await get(thumbURL, accept: "image/png,image/jpeg,image/webp"),
              ["image/png", "image/jpeg", "image/webp"].contains(response.mimeType ?? ""),
              bytes.count <= 512 * 1024 else { return nil }
        let credit = ImageCredit(bytes: bytes, artist: "", license: "Wikipedia", licenseURL: nil, source: article)
        await MainActor.run {
            if imageCache.count >= 48 { imageCache.removeAll() }
            imageCache[thumbURL] = credit
        }
        return credit
    }

    private static func validatedWikimediaURL(_ raw: String) -> URL? {
        let absolute = raw.hasPrefix("//") ? "https:" + raw : raw
        guard var parts = URLComponents(string: absolute),
              parts.scheme == "https",
              let host = parts.host,
              ["upload.wikimedia.org", "thumb.wikimedia.org"].contains(host),
              parts.port == nil, parts.user == nil, parts.password == nil else { return nil }
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    private static func fetchWikidataFacts(qid: String) async -> String? {
        guard qid.hasPrefix("Q"), qid.dropFirst().allSatisfy(\.isNumber),
              let url = URL(string: "https://www.wikidata.org/w/api.php?action=wbgetentities&ids=\(qid)&props=claims&format=json"),
              let (data, _) = await get(url, accept: "application/json"),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entities = root["entities"] as? [String: Any],
              let entity = entities[qid] as? [String: Any],
              let claims = entity["claims"] as? [String: Any] else { return nil }
        var facts: [String] = []
        if let born = wikidataYear(from: claims["P569"]) {
            if let died = wikidataYear(from: claims["P570"]) {
                facts.append("\(born)-\(died)")
            } else {
                let age = Calendar(identifier: .gregorian).component(.year, from: Date()) - born
                if age > 0, age < 120 {
                    facts.append("Born \(born) (age \(age))")
                } else {
                    facts.append("Born \(born)")
                }
            }
        } else if let released = wikidataYear(from: claims["P577"] ?? claims["P585"]) {
            facts.append("\(released)")
        }
        if let pop = wikidataQuantity(from: claims["P1082"]) {
            facts.append("Pop. \(formatCompactNumber(pop))")
        }
        return facts.isEmpty ? nil : facts.prefix(2).joined(separator: " · ")
    }

    private static func wikidataYear(from claimList: Any?) -> Int? {
        guard let arr = claimList as? [[String: Any]],
              let mainsnak = arr.first?["mainsnak"] as? [String: Any],
              let datavalue = mainsnak["datavalue"] as? [String: Any],
              let value = datavalue["value"] as? [String: Any],
              let time = value["time"] as? String else { return nil }
        let trimmed = time.hasPrefix("+") ? String(time.dropFirst()) : time
        guard !trimmed.hasPrefix("-") else { return nil }
        let prefix = trimmed.prefix(4)
        return Int(prefix)
    }

    private static func wikidataQuantity(from claimList: Any?) -> Double? {
        guard let arr = claimList as? [[String: Any]],
              let mainsnak = arr.first?["mainsnak"] as? [String: Any],
              let datavalue = mainsnak["datavalue"] as? [String: Any],
              let value = datavalue["value"] as? [String: Any],
              let amount = value["amount"] as? String else { return nil }
        return Double(amount.trimmingCharacters(in: CharacterSet(charactersIn: "+")))
    }

    private static func formatCompactNumber(_ n: Double) -> String {
        if n >= 1_000_000_000 { return String(format: "%.1fB", n / 1_000_000_000) }
        if n >= 1_000_000 { return String(format: "%.1fM", n / 1_000_000) }
        if n >= 1_000 { return String(format: "%.0fK", n / 1_000) }
        return String(Int(n))
    }

    static func conciseExtract(_ extract: String) -> String {
        let singleLine = extract.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let sentenceEnd = singleLine.range(of: ". "),
           singleLine.distance(from: singleLine.startIndex, to: sentenceEnd.lowerBound) >= 35 {
            let firstSentence = String(singleLine[...sentenceEnd.lowerBound])
            if firstSentence.count <= 170 { return firstSentence }
        }
        if singleLine.count > 170 {
            let cutoff = singleLine.index(singleLine.startIndex, offsetBy: 167)
            if let lastSpace = singleLine[..<cutoff].lastIndex(of: " ") {
                return String(singleLine[..<lastSpace]) + "..."
            }
            return String(singleLine[..<cutoff]) + "..."
        }
        return singleLine
    }

    private struct SummaryAnswer: Decodable {
        struct Thumb: Decodable { let source: String? }
        let extract: String?
        let wikibaseItem: String?
        let thumbnail: Thumb?
        enum CodingKeys: String, CodingKey {
            case extract, thumbnail
            case wikibaseItem = "wikibase_item"
        }
    }

    private static func get(_ url: URL, accept: String) async -> (Data, HTTPURLResponse)? {
        var request = URLRequest(url: url)
        request.setValue("Search/\(Updater.version) (https://github.com/battlemountain2/Search)", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await EngineSuggest.previewSession.data(for: request),
              let response = response as? HTTPURLResponse, response.statusCode == 200 else { return nil }
        return (data, response)
    }

    private static let searchIntent: Set<String> = [
        "near", "me", "trade", "rumors", "rumor", "stats", "news", "height", "weight",
        "age", "net", "worth", "salary", "price", "cost", "buy", "review", "reviews",
        "login", "sign", "download", "lyrics", "meaning", "vs", "versus", "score",
        "schedule", "tickets", "reddit", "youtube", "how", "why", "what", "when",
        "where", "who", "best", "top", "cheapest"
    ]

    private static let romanMap: [String: String] = [
        "i": "1", "ii": "2", "iii": "3", "iv": "4", "v": "5",
        "vi": "6", "vii": "7", "viii": "8", "ix": "9", "x": "10"
    ]

    private static func normalizeNumerals(_ tokens: [String]) -> [String] {
        tokens.map { romanMap[$0] ?? $0 }
    }

    private static func prefixMatch(_ query: [String], _ target: [String]) -> Bool {
        guard query.count == target.count, query.count >= 2, (query.last?.count ?? 0) >= 2 else { return false }
        return Array(query.dropLast()) == Array(target.dropLast()) && target.last!.hasPrefix(query.last!)
    }

    private static func stripHTML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private struct Answer: Decodable {
        let pages: [Page]
    }

    private struct Page: Decodable {
        struct Picture: Decodable { let url: String }
        let key: String
        let title: String
        let description: String?
        let matchedTitle: String?
        let excerpt: String?
        let thumbnail: Picture?

        enum CodingKeys: String, CodingKey {
            case key, title, description, excerpt, thumbnail
            case matchedTitle = "matched_title"
        }

        var summary: String? {
            guard let text = description?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  !title.lowercased().hasSuffix("(disambiguation)")
            else { return nil }
            let low = text.lowercased()
            let disambigTerms = [
                "topics referred to by the same term", "surname list", "name list",
                "given name", "male given name", "female given name", "family name",
                "disambiguation page", "wikimedia disambiguation page"
            ]
            if disambigTerms.contains(low) || low.contains("disambiguation") || low.hasPrefix("list of people") {
                return nil
            }
            return text
        }
    }

    private struct CommonsAnswer: Decodable {
        struct Query: Decodable {
            struct Page: Decodable {
                struct Info: Decodable {
                    struct Metadata: Decodable { let value: String }
                    let descriptionurl: URL
                    let extmetadata: [String: Metadata]
                }
                let imageinfo: [Info]?
            }
            let pages: [Page]
        }
        let query: Query
    }
}
