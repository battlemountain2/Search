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
        endpoint.queryItems = [URLQueryItem(name: "q", value: words), URLQueryItem(name: "limit", value: "2")]
        return endpoint.url
    }

    static func fetch(_ url: URL) async -> Match? {
        guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "q" })?.value,
              let (data, _) = await get(url, accept: "application/json") else { return nil }
        return parse(data, matching: query)
    }

    static func parse(_ data: Data, matching query: String) -> Match? {
        let words = tokens(query)
        guard !words.isEmpty, let pages = (try? JSONDecoder().decode(Answer.self, from: data))?.pages,
              let page = pages.first, let description = page.summary,
              !page.key.isEmpty, !page.title.isEmpty else { return nil }
        let title = tokens(page.title)
        let alias = page.matchedTitle.map(tokens)
        // An exact title or redirect is strong. A first-name match is allowed
        // only for a pictured person when the next result is not another
        // article with the same leading name.
        let person = words.count == 1 && words[0].count >= 5 && title.count > 1 &&
            title.first == words.first && description.lowercased().contains("born ") &&
            page.thumbnail != nil &&
            !pages.dropFirst().contains { $0.summary != nil && tokens($0.title).first == words.first }
        guard title == words || alias == words || person else { return nil }

        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard let key = page.key.addingPercentEncoding(withAllowedCharacters: allowed),
              key != ".", key != "..",
              let article = URL(string: "https://en.wikipedia.org/wiki/" + key) else { return nil }
        let offer = Suggestion(key: page.title, title: description, url: article, kind: .wikipedia)
        return Match(offer: offer, thumbnail: page.thumbnail.flatMap { Thumbnail($0.url) })
    }

    static func fetchImage(_ thumbnail: Thumbnail) async -> ImageCredit? {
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
        return ImageCredit(bytes: bytes, artist: credit, license: license,
                           licenseURL: licenseURL?.host == "creativecommons.org" ? licenseURL : nil,
                           source: info.descriptionurl)
    }

    static func fetchSummary(for articleURL: URL) async -> String? {
        guard articleURL.scheme == "https", articleURL.host == "en.wikipedia.org",
              articleURL.path.hasPrefix("/wiki/") else { return nil }
        let key = String(articleURL.path.dropFirst("/wiki/".count))
        guard !key.isEmpty, !key.contains("/"),
              let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/" + key),
              let (data, _) = await get(url, accept: "application/json"),
              let summary = try? JSONDecoder().decode(SummaryAnswer.self, from: data),
              let raw = summary.extract?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return conciseExtract(raw)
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
        let extract: String?
    }

    private static func get(_ url: URL, accept: String) async -> (Data, HTTPURLResponse)? {
        var request = URLRequest(url: url)
        request.setValue("Search/\(Updater.version) (https://github.com/battlemountain2/Search)", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await EngineSuggest.previewSession.data(for: request),
              let response = response as? HTTPURLResponse, response.statusCode == 200 else { return nil }
        return (data, response)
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
        let thumbnail: Picture?

        enum CodingKeys: String, CodingKey {
            case key, title, description, thumbnail
            case matchedTitle = "matched_title"
        }

        var summary: String? {
            guard let text = description?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  !title.lowercased().hasSuffix("(disambiguation)"),
                  !["topics referred to by the same term", "surname list", "given name", "disambiguation page"].contains(text.lowercased())
            else { return nil }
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
