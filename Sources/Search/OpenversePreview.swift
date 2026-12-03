import Foundation

/// One optional artwork lookup for an already matched Wikipedia article.
enum OpenversePreview {
    private struct Response: Decodable {
        let results: [Image]
    }

    private struct Image: Decodable {
        let id: UUID
        let title: String
        let creator: String?
        let license: String
        let licenseVersion: String
        let licenseURL: URL
        let mature: Bool
        let originalSource: URL?

        enum CodingKeys: String, CodingKey {
            case id, title, creator, license, mature
            case licenseVersion = "license_version"
            case licenseURL = "license_url"
            case originalSource = "foreign_landing_url"
        }
    }

    struct Candidate: Equatable {
        let thumbnail: URL
        let page: URL
        let creator: String
        let license: String
        let licenseURL: URL
        let originalSource: URL?
    }

    @MainActor private static var cache: [String: (date: Date, credit: WikipediaPreview.ImageCredit?)] = [:]
    @MainActor private static var retryAfter = Date.distantPast

    @MainActor static func fetch(for title: String,
                                 avoiding existing: WikipediaPreview.ImageCredit? = nil) async -> WikipediaPreview.ImageCredit? {
        let subject = normalized(title)
        guard subject.count >= 5, subject.count <= 80, !Task.isCancelled,
              Date() >= retryAfter else { return nil }
        let key = subject + "|" + (existing?.source.absoluteString ?? "")
        if let entry = cache[key], Date().timeIntervalSince(entry.date) < 600 {
            return entry.credit
        }

        var search = URLComponents()
        search.scheme = "https"
        search.host = "api.openverse.org"
        search.path = "/v1/images/"
        search.queryItems = [
            .init(name: "q", value: "\"\(title)\""),
            .init(name: "category", value: "photograph"),
            .init(name: "license", value: "by,by-sa,cc0,pdm"),
            .init(name: "page_size", value: "10"),
        ]
        guard let url = search.url,
              let (data, response) = await request(url, accept: "application/json") else { return nil }
        if response.statusCode == 429 {
            let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 600
            retryAfter = Date().addingTimeInterval(min(max(seconds, 60), 86_400))
            return nil
        }
        guard response.statusCode == 200, !Task.isCancelled else { return nil }

        var credit: WikipediaPreview.ImageCredit?
        let excluded = existing?.sourceURLs ?? []
        for candidate in candidates(data, title: title).filter({
            excluded.isDisjoint(with: [$0.page, $0.originalSource].compactMap { $0 })
        }).prefix(2) {
            guard !Task.isCancelled else { return nil }
            guard let (image, reply) = await request(candidate.thumbnail, accept: "image/jpeg,image/png,image/webp"),
                  reply.statusCode == 200,
                  ["image/jpeg", "image/png", "image/webp"].contains(reply.mimeType ?? ""),
                  image.count <= 256 * 1024 else { continue }
            let result = WikipediaPreview.ImageCredit(bytes: image, artist: candidate.creator, license: candidate.license,
                                                      licenseURL: candidate.licenseURL, source: candidate.page,
                                                      originalSource: candidate.originalSource)
            guard existing?.matchesArtwork(result) != true else { continue }
            credit = result
            break
        }

        guard !Task.isCancelled else { return nil }
        if cache.count >= 32 { cache.removeAll() }
        cache[key] = (Date(), credit)
        return credit
    }

    static func match(_ data: Data, title: String) -> Candidate? {
        candidates(data, title: title).first
    }

    private static func candidates(_ data: Data, title: String) -> [Candidate] {
        guard let answer = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        let key = normalized(title)
        return answer.results.filter { !$0.mature }.compactMap { image in
            let words = normalized(image.title).split(separator: " ")
            let bare = words.last.flatMap { Int($0) }.map { (1800...2099).contains($0) } == true
                ? words.dropLast().joined(separator: " ") : words.joined(separator: " ")
            guard [key, "portrait of " + key, key + " portrait"].contains(bare),
                  let license = creditLicense(image) else { return nil }
            let id = image.id.uuidString.lowercased()
            guard let thumbnail = URL(string: "https://api.openverse.org/v1/images/\(id)/thumb/"),
                  let page = URL(string: "https://openverse.org/image/\(id)") else { return nil }
            return Candidate(thumbnail: thumbnail, page: page,
                             creator: image.creator?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                             license: license.name, licenseURL: license.url, originalSource: image.originalSource)
        }
    }

    private static func creditLicense(_ image: Image) -> (name: String, url: URL)? {
        let version = image.licenseVersion
        let name: String
        let path: String
        switch image.license {
        case "by", "by-sa":
            guard ["1.0", "2.0", "2.5", "3.0", "4.0"].contains(version),
                  image.creator?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return nil }
            name = "CC " + image.license.uppercased() + " " + version
            path = "/licenses/\(image.license)/\(version)"
        case "cc0":
            name = "CC0 1.0"
            path = "/publicdomain/zero/1.0"
        case "pdm":
            name = "Public Domain Mark"
            path = "/publicdomain/mark/1.0"
        default:
            return nil
        }
        let license = image.licenseURL
        guard ["http", "https"].contains(license.scheme ?? ""), license.host == "creativecommons.org",
              license.path == path, license.user == nil, license.password == nil, license.port == nil,
              let url = URL(string: "https://creativecommons.org\(path)/") else { return nil }
        return (name, url)
    }

    private static func normalized(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0 != "'" && $0 != "’" }
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }

    private static func request(_ url: URL, accept: String) async -> (Data, HTTPURLResponse)? {
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("Search/\(Updater.version) (https://github.com/battlemountain2/Search)", forHTTPHeaderField: "User-Agent")
        guard !Task.isCancelled,
              let (data, response) = try? await EngineSuggest.previewSession.data(for: request),
              let http = response as? HTTPURLResponse, http.url?.host == "api.openverse.org" else { return nil }
        return (data, http)
    }
}
