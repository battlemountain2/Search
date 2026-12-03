import Foundation
import ImageIO
import CoreGraphics

enum WikipediaPreview {
    struct Match {
        let offer: Suggestion
        let thumbnail: Thumbnail?
        let posterURL: URL?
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
        var originalSource: URL? = nil
        var canonicalKey: String? = nil
        var fingerprint: UInt64? = nil

        init(bytes: Data, artist: String, license: String, licenseURL: URL?, source: URL,
             originalSource: URL? = nil, canonicalKey: String? = nil, fingerprint: UInt64? = nil) {
            self.bytes = bytes
            self.artist = artist
            self.license = license
            self.licenseURL = licenseURL
            self.source = source
            self.originalSource = originalSource
            self.canonicalKey = canonicalKey ?? WikipediaPreview.canonicalFileKey(from: source)
                ?? originalSource.flatMap(WikipediaPreview.canonicalFileKey(from:))
            self.fingerprint = fingerprint ?? WikipediaPreview.averageHash(of: bytes)
        }

        var sourceURLs: Set<URL> { Set([source, originalSource].compactMap { $0 }) }

        func matchesArtwork(_ other: Self) -> Bool {
            if !sourceURLs.isDisjoint(with: other.sourceURLs) { return true }
            if let canonicalKey, let otherKey = other.canonicalKey, canonicalKey == otherKey { return true }
            if bytes == other.bytes { return true }
            if let a = fingerprint, let b = other.fingerprint, (a ^ b).nonzeroBitCount <= 6 { return true }
            return false
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.bytes == rhs.bytes && lhs.artist == rhs.artist && lhs.license == rhs.license
                && lhs.licenseURL == rhs.licenseURL && lhs.source == rhs.source && lhs.originalSource == rhs.originalSource
        }

        var sourceLabel: String {
            switch source.host {
            case "commons.wikimedia.org": return "Wikimedia Commons"
            case "openverse.org": return "Openverse"
            case "www.tvmaze.com": return "TVmaze"
            case "music.apple.com", "movies.apple.com", "tv.apple.com", "podcasts.apple.com", "itunes.apple.com":
                return "Apple Media"
            default: return "Wikipedia"
            }
        }
    }

    static func canonicalFileKey(from url: URL) -> String? {
        let last = url.lastPathComponent
        if last.hasPrefix("File:") {
            return normalizedImageStem(String(last.dropFirst("File:".count)))
        }
        let segments = url.pathComponents
        if let thumbIndex = segments.firstIndex(of: "thumb"), thumbIndex + 3 < segments.count {
            return normalizedImageStem(segments[thumbIndex + 3])
        }
        if segments.contains("wikipedia"), !last.isEmpty, last != "/",
           ["jpg", "jpeg", "png", "webp"].contains((last as NSString).pathExtension.lowercased()) {
            return normalizedImageStem(last)
        }
        return nil
    }

    private static func normalizedImageStem(_ rawName: String) -> String? {
        let decoded = rawName.removingPercentEncoding ?? rawName
        let stem = (decoded as NSString).deletingPathExtension
        let words = tokens(stem).filter { !["crop", "cropped", "retouched", "portrait", "thumb"].contains($0) }
        guard !words.isEmpty else { return nil }
        return words.joined(separator: " ")
    }

    static func averageHash(of data: Data) -> UInt64? {
        guard data.count >= 12,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = 8
        let height = 8
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let total = pixels.reduce(0) { $0 + Int($1) }
        let mean = total / pixels.count
        var hash: UInt64 = 0
        for (idx, px) in pixels.enumerated() where Int(px) >= mean {
            hash |= (1 << UInt64(idx))
        }
        return hash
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
    @MainActor private static var searchInFlight: [String: Task<Match?, Never>] = [:]
    @MainActor private static var imageCache: [URL: ImageCredit] = [:]
    @MainActor private static var imageInFlight: [URL: Task<ImageCredit?, Never>] = [:]
    @MainActor private static var summaryCache: [URL: SummaryDetails] = [:]
    @MainActor private static var summaryInFlight: [URL: Task<SummaryDetails?, Never>] = [:]

    struct SummaryDetails {
        let text: String
        let thumbnailURL: URL?
        let imageNames: [String]
    }

    static func fetch(_ url: URL) async -> Match? {
        guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "q" })?.value else { return nil }
        let cacheKey = query.lowercased()
        if let cached = await MainActor.run(body: { searchCache[cacheKey] }) { return cached }
        let task = await MainActor.run { () -> Task<Match?, Never> in
            if let running = searchInFlight[cacheKey] { return running }
            let created = Task<Match?, Never> {
                defer { Task { @MainActor in searchInFlight.removeValue(forKey: cacheKey) } }
                let outcome = await lookup(url, matching: query)
                guard case .matched(let match) = outcome else { return nil }
                await MainActor.run {
                    if searchCache.count >= 64 { searchCache.removeAll() }
                    searchCache[cacheKey] = match
                }
                return match
            }
            searchInFlight[cacheKey] = created
            return created
        }
        return await task.value
    }

    struct SuggestionArtwork {
        let credit: ImageCredit?
        let match: Match
        var article: Suggestion { match.offer }
    }

    private enum LookupOutcome {
        case matched(Match)
        case miss
        case failed
    }

    private struct ArtworkTaskResult {
        let artwork: SuggestionArtwork?
        let cacheable: Bool
    }

    @MainActor private static var artworkCache: [String: (date: Date, artwork: SuggestionArtwork?)] = [:]
    @MainActor private static var artworkInFlight: [String: Task<ArtworkTaskResult, Never>] = [:]

    static func artworkQuestion(for text: String) -> URL? {
        let words = tokens(text)
        let distinctiveTitle = words.count == 1 && ((words.first?.count ?? 0) >= 8 || acronymExpansions[words.first ?? ""] != nil)
        guard distinctiveTitle || (2...6).contains(words.count),
              !words.contains(where: searchIntent.contains) else { return nil }
        return question(for: text)
    }

    static func suggestionArtwork(for text: String) async -> SuggestionArtwork? {
        guard let url = artworkQuestion(for: text) else { return nil }
        let key = text.lowercased()
        if let cached = await MainActor.run(body: { artworkCache[key] }),
           Date().timeIntervalSince(cached.date) < 600 { return cached.artwork }

        let task = await MainActor.run { () -> Task<ArtworkTaskResult, Never> in
            if let running = artworkInFlight[key] { return running }
            let created = Task<ArtworkTaskResult, Never> {
                defer { Task { @MainActor in artworkInFlight.removeValue(forKey: key) } }
                let outcome = await lookup(url, matching: text, exactOnly: true)
                switch outcome {
                case .failed:
                    return ArtworkTaskResult(artwork: nil, cacheable: false)
                case .miss:
                    return ArtworkTaskResult(artwork: nil, cacheable: true)
                case .matched(let match):
                    let image: ImageCredit? = if let thumbnail = match.thumbnail {
                        await fetchImage(thumbnail)
                    } else if let poster = match.posterURL {
                        await fetchArticleThumbnail(from: poster, article: match.offer.url)
                    } else { nil }
                    return ArtworkTaskResult(artwork: SuggestionArtwork(credit: image, match: match), cacheable: true)
                }
            }
            artworkInFlight[key] = created
            return created
        }
        let result = await task.value
        guard !Task.isCancelled else { return nil }
        if result.cacheable {
            await MainActor.run {
                if artworkCache.count >= 64 { artworkCache.removeAll() }
                artworkCache[key] = (Date(), result.artwork)
            }
        }
        return result.artwork
    }

    private static func lookup(_ pageURL: URL, matching query: String, exactOnly: Bool = false) async -> LookupOutcome {
        var sawHTTPResponse = false
        if var title = URLComponents(url: pageURL, resolvingAgainstBaseURL: false) {
            title.path = "/w/rest.php/v1/search/title"
            if let url = title.url {
                switch await fetchURL(url, accept: "application/json") {
                case .ok(let data, _):
                    sawHTTPResponse = true
                    if let match = parse(data, matching: query, exactOnly: exactOnly) {
                        return .matched(match)
                    }
                case .notFound:
                    sawHTTPResponse = true
                case .failed:
                    break
                }
            }
        }
        guard !Task.isCancelled else { return .failed }
        switch await fetchURL(pageURL, accept: "application/json") {
        case .ok(let data, _):
            if let match = parse(data, matching: query, exactOnly: exactOnly) {
                return .matched(match)
            }
            return .miss
        case .notFound:
            return .miss
        case .failed:
            return sawHTTPResponse ? .miss : .failed
        }
    }

    static func parse(_ data: Data, matching query: String, exactOnly: Bool = false) -> Match? {
        let words = tokens(query)
        guard !words.isEmpty,
              !words.contains(where: searchIntent.contains),
              let pages = (try? JSONDecoder().decode(Answer.self, from: data))?.pages else { return nil }
        let normWords = normalizeNumerals(words)
        let matchingPages: [Page]
        if exactOnly {
            let strictExact = pages.filter { page in
                ([page.title] + (page.matchedTitle.map { [$0] } ?? [])).contains {
                    normalizeNumerals(tokens($0)) == normWords
                }
            }
            if !strictExact.isEmpty {
                matchingPages = strictExact
            } else {
                matchingPages = pages.filter { page in
                    page.summary != nil &&
                        normalizeNumerals(tokens(stripParenthetical(page.title))) == normWords
                }
            }
        } else {
            matchingPages = pages
        }
        let shortSuffix = words.count > 1 && words.last?.count == 1 && words.last?.first?.isLetter == true
        let eligible = shortSuffix && !exactOnly ? matchingPages.filter { page in
            ([page.title] + (page.matchedTitle.map { [$0] } ?? [])).contains {
                let title = tokens($0)
                return title.count == words.count && title.dropLast() == words.dropLast()
                    && title.last?.hasPrefix(words.last ?? "") == true
            }
        } : matchingPages
        let topics = eligible.filter { $0.summary != nil }
        let bestTitle = topics.first { page in
            ([page.title] + (page.matchedTitle.map { [$0] } ?? [])).contains {
                let title = normalizeNumerals(tokens($0))
                return title == normWords || prefixMatch(normWords, title)
            }
        }
        guard !exactOnly || matchingPages.count == 1,
              let page = bestTitle ?? topics.first,
              let description = page.summary,
              !page.key.isEmpty, !page.title.isEmpty else { return nil }
        let title = tokens(page.title)
        let alias = page.matchedTitle.map(tokens)
        let normTitle = normalizeNumerals(title)
        let normAlias = alias.map(normalizeNumerals)
        let strippedTitle = normalizeNumerals(tokens(stripParenthetical(page.title)))
        let exact = normTitle == normWords || normAlias == normWords || strippedTitle == normWords
        let prefix = (shortSuffix && !exactOnly) || prefixMatch(normWords, normTitle)
            || (normAlias.map { prefixMatch(normWords, $0) } ?? false)
        let distinctiveName = normWords.count == 1 && normWords[0].count >= 5 && normTitle.first == normWords[0]
            && !pages.contains { $0.key != page.key && tokens($0.title).first == words[0] && $0.summary != nil }
        let singleToken = words.count == 1 && (words[0].count >= 4 || acronymExpansions[words[0]] != nil) &&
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
            if normWords.count == normTitle.count,
               zip(normWords, normTitle).enumerated().allSatisfy({ idx, pair in
                   let (qWord, tWord) = pair
                   if qWord == tWord { return true }
                   guard idx == normWords.count - 1 else { return false }
                   return fuzzyTokenMatch(qWord, tWord)
               }) {
                return true
            }
            guard page.thumbnail != nil else { return false }
            let context = titleSet + tokens(description) + (page.excerpt.map { tokens(stripHTML($0)) } ?? [])
            return normWords.allSatisfy { w in
                guard w.count >= 2 else { return true }
                let singular = w.hasSuffix("s") && w.count > 3 ? String(w.dropLast()) : w
                return context.contains { tok in tok == w || tok == singular }
            }
        }()
        guard exact || prefix || distinctiveName || singleToken || multiTopic else { return nil }

        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard let key = page.key.addingPercentEncoding(withAllowedCharacters: allowed),
              key != ".", key != "..",
              let article = URL(string: "https://en.wikipedia.org/wiki/" + key) else { return nil }
        let offer = Suggestion(key: page.title, title: description, url: article, kind: .wikipedia)
        let imageURL = page.thumbnail?.url
        let thumbnail = imageURL.flatMap(Thumbnail.init)
        let validated = imageURL.flatMap(validatedWikimediaURL)
        let posterURL = validated.flatMap { url in
            url.path.hasPrefix("/wikipedia/") && !url.path.hasPrefix("/wikipedia/commons/") ? url : nil
        }
        return Match(offer: offer, thumbnail: thumbnail, posterURL: posterURL)
    }

    static func fetchImage(_ thumbnail: Thumbnail) async -> ImageCredit? {
        if let cached = await MainActor.run(body: { imageCache[thumbnail.url] }) { return cached }
        let task = await MainActor.run { () -> Task<ImageCredit?, Never> in
            if let running = imageInFlight[thumbnail.url] { return running }
            let created = Task<ImageCredit?, Never> {
                defer { Task { @MainActor in imageInFlight.removeValue(forKey: thumbnail.url) } }
                let image = await fetchCommonsImage(named: thumbnail.filename, thumbnailURL: thumbnail.url)
                if let image { rememberImage(image, at: thumbnail.url) }
                return image
            }
            imageInFlight[thumbnail.url] = created
            return created
        }
        return await task.value
    }

    static func alternateImage(for offer: Suggestion, avoiding existing: ImageCredit) async -> ImageCredit? {
        async let category = categoryImageNames(for: offer.key, lead: existing.source)
        let named = await fetchSummaryDetails(for: offer.url)?.imageNames ?? []
        let filenames = named + (await category)
        let leadName = String(existing.source.lastPathComponent.dropFirst("File:".count))
        let leadIdentity = imageIdentity(leadName)
        var tried = Set<[String]>()
        for name in filenames.filter({ imageIdentity($0) != leadIdentity }).prefix(6) {
            guard !Task.isCancelled else { return nil }
            guard tried.insert(imageIdentity(name)).inserted else { continue }
            if let image = await fetchCommonsImage(named: name, avoiding: existing) { return image }
        }
        return nil
    }

    private static func imageIdentity(_ name: String) -> [String] {
        tokens((name as NSString).deletingPathExtension).filter { !["crop", "cropped", "retouched"].contains($0) }
    }

    private static func categoryImageNames(for title: String, lead: URL) async -> [String] {
        guard lead.host == "commons.wikimedia.org", lead.lastPathComponent.hasPrefix("File:"),
              !title.contains("|") else { return [] }
        var endpoint = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        endpoint.queryItems = [
            .init(name: "action", value: "query"), .init(name: "list", value: "categorymembers"),
            .init(name: "cmtitle", value: "Category:" + title), .init(name: "cmtype", value: "file"),
            .init(name: "cmlimit", value: "30"), .init(name: "format", value: "json"),
        ]
        guard let url = endpoint.url, let (data, _) = await get(url, accept: "application/json") else { return [] }
        return matchingCategoryImageNames(data, title: title, lead: lead.lastPathComponent)
    }

    static func matchingCategoryImageNames(_ data: Data, title: String, lead: String) -> [String] {
        struct Response: Decodable {
            struct Query: Decodable {
                struct Member: Decodable { let title: String }
                let categorymembers: [Member]
            }
            let query: Query
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        let members = response.query.categorymembers.map(\.title).filter { $0.hasPrefix("File:") }
        guard members.contains(where: { tokens($0) == tokens(lead) }) else { return [] }
        let subject = tokens(title)
        let leadIdentity = imageIdentity(String(lead.dropFirst("File:".count)))
        return members.compactMap { member in
            let file = String(member.dropFirst("File:".count))
            let identity = imageIdentity(file)
            guard ["jpg", "jpeg", "png", "webp"].contains((file as NSString).pathExtension.lowercased()),
                  identity.starts(with: subject), identity != leadIdentity,
                  identity.dropFirst(subject.count).contains(where: {
                      ["performing", "portrait", "concert", "at"].contains($0) || (Int($0).map { (1800...2099).contains($0) } ?? false)
                  }) else { return nil }
            return file
        }
    }

    private static func fetchCommonsImage(named name: String, thumbnailURL: URL? = nil,
                                          avoiding existing: ImageCredit? = nil) async -> ImageCredit? {
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "commons.wikimedia.org"
        endpoint.path = "/w/api.php"
        endpoint.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "titles", value: "File:" + name),
            URLQueryItem(name: "prop", value: "imageinfo"),
            URLQueryItem(name: "iiprop", value: "url|extmetadata"),
            URLQueryItem(name: "iiurlwidth", value: "120"),
            URLQueryItem(name: "iiextmetadatafilter", value: "Artist|Attribution|LicenseShortName|LicenseUrl"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "formatversion", value: "2")
        ]
        guard let url = endpoint.url,
              let (data, _) = await get(url, accept: "application/json"),
              let info = (try? JSONDecoder().decode(CommonsAnswer.self, from: data))?.query.pages.first?.imageinfo?.first,
              info.descriptionurl.scheme == "https", info.descriptionurl.host == "commons.wikimedia.org",
              existing?.sourceURLs.contains(info.descriptionurl) != true,
              let thumbnailURL = thumbnailURL ?? info.thumburl.flatMap(validatedWikimediaURL),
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
              let (bytes, response) = await get(thumbnailURL, accept: "image/png,image/jpeg,image/webp"),
              ["image/png", "image/jpeg", "image/webp"].contains(response.mimeType ?? ""),
              bytes.count <= 256 * 1024 else { return nil }
        let creditResult = ImageCredit(bytes: bytes, artist: credit, license: license,
                                       licenseURL: licenseURL?.host == "creativecommons.org" ? licenseURL : nil,
                                       source: info.descriptionurl)
        return existing?.matchesArtwork(creditResult) == true ? nil : creditResult
    }

    @MainActor private static func rememberImage(_ image: ImageCredit, at url: URL) {
        if imageCache.count >= 48 { imageCache.removeAll() }
        imageCache[url] = image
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
              let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/" + key) else { return nil }
        let task = await MainActor.run { () -> Task<SummaryDetails?, Never> in
            if let running = summaryInFlight[articleURL] { return running }
            let created = Task<SummaryDetails?, Never> {
                defer { Task { @MainActor in summaryInFlight.removeValue(forKey: articleURL) } }
                guard let (data, _) = await get(url, accept: "application/json"),
                      let parsed = parseSummaryPayload(data) else { return nil }
                let extract = conciseExtract(parsed.extract)
                let details: (facts: String?, imageNames: [String])? = if let qid = parsed.qid {
                    await fetchWikidataDetails(qid: qid)
                } else { nil }
                let text = details?.facts.map { "\($0) · \(extract)" } ?? extract
                let result = SummaryDetails(text: text, thumbnailURL: parsed.thumbnailURL, imageNames: details?.imageNames ?? [])
                await MainActor.run {
                    if summaryCache.count >= 64 { summaryCache.removeAll() }
                    summaryCache[articleURL] = result
                }
                return result
            }
            summaryInFlight[articleURL] = created
            return created
        }
        return await task.value
    }

    static func parseSummaryPayload(_ data: Data) -> (extract: String, qid: String?, thumbnailURL: URL?)? {
        guard let summary = try? JSONDecoder().decode(SummaryAnswer.self, from: data),
              let raw = summary.extract?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return (raw, summary.wikibaseItem, summary.thumbnail?.source.flatMap(validatedWikimediaURL))
    }

    /// Downloads lead posters/artwork from `upload.wikimedia.org` returned by Wikipedia summary.
    /// Commons URLs route through `fetchImage` so Commons creator and CC license credits stay intact.
    static func fetchArticleThumbnail(from thumbURL: URL, article: URL) async -> ImageCredit? {
        if let commonsThumb = Thumbnail(thumbURL.absoluteString) {
            return await fetchImage(commonsThumb)
        }
        if let cached = await MainActor.run(body: { imageCache[thumbURL] }) { return cached }
        guard !Task.isCancelled,
              thumbURL.scheme == "https",
              let host = thumbURL.host,
              ["upload.wikimedia.org", "thumb.wikimedia.org"].contains(host),
              let (bytes, response) = await get(thumbURL, accept: "image/png,image/jpeg,image/webp"),
              ["image/png", "image/jpeg", "image/webp"].contains(response.mimeType ?? ""),
              bytes.count <= 512 * 1024 else { return nil }
        let credit = ImageCredit(
            bytes: bytes, artist: "", license: "Wikipedia", licenseURL: nil,
            source: article, originalSource: thumbURL,
            canonicalKey: canonicalFileKey(from: thumbURL)
        )
        await rememberImage(credit, at: thumbURL)
        return credit
    }

    enum MediaFallbackKind: Equatable {
        case tvShow(String)
        case film(String)
        case album(String)
        case book(String)
    }

    static func mediaFallbackKind(for offer: Suggestion) -> MediaFallbackKind? {
        let titleLow = offer.key.lowercased()
        let descLow = offer.title.lowercased()
        let cleanTitle = stripParenthetical(offer.key)
        guard cleanTitle.count >= 2 else { return nil }
        let tvTerms = ["(tv series)", "(miniseries)", "(television series)", "television series", "tv series", "miniseries", "sitcom", "animated series"]
        if tvTerms.contains(where: { titleLow.contains($0) || descLow.contains($0) }) {
            return .tvShow(cleanTitle)
        }
        let filmTerms = ["(film)", "(movie)", " film", "motion picture", "animated feature"]
        if filmTerms.contains(where: { titleLow.contains($0) || descLow.contains($0) }) {
            return .film(cleanTitle)
        }
        let albumTerms = ["(album)", "(ep)", "(soundtrack)", "studio album", "debut album", "mixtape", "soundtrack album"]
        if albumTerms.contains(where: { titleLow.contains($0) || descLow.contains($0) }) {
            return .album(cleanTitle)
        }
        let bookTerms = ["(novel)", "(book)", " novel", "non-fiction book", "memoir", "biography"]
        if bookTerms.contains(where: { titleLow.contains($0) || descLow.contains($0) }) {
            return .book(cleanTitle)
        }
        return nil
    }

    static func stripParenthetical(_ title: String) -> String {
        guard let paren = title.range(of: " ("), title.hasSuffix(")") else { return title }
        return String(title[..<paren.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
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

    private static func fetchWikidataDetails(qid: String) async -> (facts: String?, imageNames: [String])? {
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
        return (facts.isEmpty ? nil : facts.prefix(2).joined(separator: " · "), wikidataImageNames(from: claims["P18"]))
    }

    static func wikidataImageNames(from claims: Any?) -> [String] {
        let statements = claims as? [[String: Any]] ?? []
        return statements.compactMap { statement in
            guard statement["rank"] as? String != "deprecated",
                  let snak = statement["mainsnak"] as? [String: Any],
                  let data = snak["datavalue"] as? [String: Any],
                  let name = data["value"] as? String, !name.isEmpty,
                  !name.contains("|"), !name.contains("/"), !name.contains(where: \.isNewline) else { return nil }
            return name
        }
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

    private enum HTTPOutcome {
        case ok(Data, HTTPURLResponse)
        case notFound
        case failed
    }

    private static func fetchURL(_ url: URL, accept: String) async -> HTTPOutcome {
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("Search/\(Updater.version) (https://github.com/battlemountain2/Search)", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await EngineSuggest.previewSession.data(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        switch http.statusCode {
        case 200: return .ok(data, http)
        case 404, 410: return .notFound
        default: return .failed
        }
    }

    private static func get(_ url: URL, accept: String) async -> (Data, HTTPURLResponse)? {
        guard case .ok(let data, let response) = await fetchURL(url, accept: accept) else { return nil }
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

    private static let acronymExpansions: [String: [String]] = [
        "ww2": ["world", "war", "2"],
        "wwii": ["world", "war", "2"],
        "ww1": ["world", "war", "1"],
        "wwi": ["world", "war", "1"]
    ]

    private static func normalizeNumerals(_ tokens: [String]) -> [String] {
        tokens.flatMap { token -> [String] in
            if let expanded = acronymExpansions[token] { return expanded }
            return [romanMap[token] ?? token]
        }
    }

    private static func fuzzyTokenMatch(_ queryWord: String, _ targetWord: String) -> Bool {
        guard queryWord.count >= 5, targetWord.count >= 5,
              queryWord.prefix(3) == targetWord.prefix(3) else { return false }
        if targetWord.hasPrefix(queryWord) { return true }
        let a = Array(queryWord)
        let b = Array(targetWord)
        guard abs(a.count - b.count) <= 1 else { return false }
        var i = 0, j = 0, edits = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                i += 1; j += 1
            } else {
                edits += 1
                if edits > 1 { return false }
                if a.count > b.count { i += 1 }
                else if b.count > a.count { j += 1 }
                else { i += 1; j += 1 }
            }
        }
        return edits + (a.count - i) + (b.count - j) <= 1
    }

    private static func prefixMatch(_ query: [String], _ target: [String]) -> Bool {
        guard query.count == target.count, query.count >= 2, (query.last?.count ?? 0) >= 2 else { return false }
        return Array(query.dropLast()) == Array(target.dropLast()) && target.last!.hasPrefix(query.last!)
    }

    private static func stripHTML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
    }

    static func completesTitle(_ suggestion: String, from typed: String) -> Bool {
        let input = tokens(typed)
        let complete = tokens(suggestion)
        guard let last = input.last, !last.isEmpty else { return false }
        if input.count == 1, complete.count == 2 {
            return last.count >= 5 && complete.first == last
        }
        return input.count == complete.count && input.dropLast() == complete.dropLast()
            && complete.last?.hasPrefix(last) == true
    }

    static func sameTitle(_ first: String, _ second: String) -> Bool {
        normalizeNumerals(tokens(first)) == normalizeNumerals(tokens(second))
    }

    private static func tokens(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0 != "'" && $0 != "’" }
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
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
                    let thumburl: String?
                    let extmetadata: [String: Metadata]
                }
                let imageinfo: [Info]?
            }
            let pages: [Page]
        }
        let query: Query
    }
}
