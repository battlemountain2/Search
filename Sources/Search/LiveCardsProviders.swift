import Foundation

extension LiveCards {
    // MARK: - Expanded Keyless Providers (MusicBrainz, Open Library, Timezone, NASA, Enriched TVmaze/Wikidata)

    @MainActor private static var geocodeCache: [String: (at: Date, place: GeocodeResponse.Place?)] = [:]

    static func parseExpandedIntent(trimmed: String, low: String, words: [String]) -> Intent? {
        // Guard against developer/docs queries: consumer knowledge/media only.
        let devTerms: Set<String> = ["docs", "documentation", "api", "sdk", "swift", "python", "javascript", "rust", "react", "css", "html", "git", "npm"]
        if !words.isEmpty && words.contains(where: devTerms.contains) { return nil }

        // Timezones & World Clock ("time in tokyo", "what time is it in london", "albuquerque nm time")
        for prefix in ["what time is it in ", "current time in ", "local time in ", "time in ", "time at "] {
            if low.hasPrefix(prefix) {
                let city = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet.whitespaces.union(.init(charactersIn: "?")))
                if city.count >= 2 && city.count <= 60 { return .timezone(city: city) }
            }
        }
        if low.hasSuffix(" time"), words.count >= 2 && words.count <= 5 {
            let city = String(trimmed.dropLast(" time".count)).trimmingCharacters(in: .whitespaces)
            let excluded: Set<String> = ["screen", "watch", "run", "real", "part", "full", "bed", "prime", "lunch", "dinner", "story", "adventure"]
            if city.count >= 2, !excluded.contains(city.lowercased()) { return .timezone(city: city) }
        }

        // Books & ISBNs ("book dune", "dune book", "isbn 9780441172719", "9780441172719")
        let strippedISBN = trimmed.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
        if (strippedISBN.count == 10 || strippedISBN.count == 13) && strippedISBN.dropLast().allSatisfy(\.isNumber)
            && (strippedISBN.last?.isNumber == true || strippedISBN.last?.lowercased() == "x") {
            return .book("isbn:\(strippedISBN)")
        }
        for prefix in ["book ", "novel ", "isbn "] {
            if low.hasPrefix(prefix) {
                let q = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if q.count >= 2 { return .book(prefix == "isbn " ? "isbn:\(q.replacingOccurrences(of: "-", with: ""))" : q) }
            }
        }
        for suffix in [" book", " novel"] where low.hasSuffix(suffix) && words.count >= 2 {
            let q = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if q.count >= 2 { return .book(q) }
        }

        // Space / NASA Imagery (explicit prefix only)
        if low == "apod" || low == "nasa apod" || low == "astronomy picture of the day" {
            return .nasaImage("galaxy nebula")
        }
        if low.hasPrefix("nasa "), words.count >= 2 {
            let q = String(trimmed.dropFirst("nasa ".count)).trimmingCharacters(in: .whitespaces)
            if q.count >= 2 { return .nasaImage(q) }
        }
        return nil
    }

    // MARK: - Enriched TVmaze Show Card

    static func buildShowCard(_ show: TVShow) async -> Suggestion? {
        guard let detail = tvShowDetail(from: show) else { return nil }
        var card = linkedCard(show.name, detail: detail, url: show.url, source: "TVmaze", icon: "tv.fill")
        if let art = await showPosterArtwork(for: show.name) {
            card.answerMeta?.artwork = art.bytes
        }
        return card
    }

    static func tvShowDetail(from show: TVShow) -> String? {
        var parts: [String] = []
        if let net = show.network?.name ?? show.webChannel?.name, !net.isEmpty {
            parts.append(net)
        }
        if let status = show.status, !status.isEmpty {
            parts.append(status)
        }
        if let year = show.premiered?.prefix(4), year.count == 4 {
            parts.append(String(year))
        }
        if let minutes = show.averageRuntime ?? show.runtime, minutes > 0 {
            parts.append("\(minutes) min")
        }
        if let ep = show._embedded?.nextepisode {
            if let s = ep.season, let n = ep.number {
                let air = ep.airdate.map { " (\($0))" } ?? ""
                parts.append(String(format: "Next S%02dE%02d%@", s, n, air))
            } else if let air = ep.airdate {
                parts.append("Next \(air)")
            }
        } else if let genre = show.genres?.first, !genre.isEmpty, parts.count < 4 {
            parts.append(genre)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Wikidata Director Helper

    static func fetchWikidataLabel(id: String) async -> String? {
        guard id.range(of: #"^Q[0-9]+$"#, options: .regularExpression) != nil,
              let url = URL(string: "https://www.wikidata.org/w/api.php?action=wbgetentities&ids=\(id)&props=labels&languages=en&format=json"),
              let data = await get(url),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entities = json["entities"] as? [String: [String: Any]],
              let labels = entities[id]?["labels"] as? [String: [String: Any]],
              let en = labels["en"]?["value"] as? String, !en.isEmpty else {
            return nil
        }
        return "Directed by \(en)"
    }

    // MARK: - MusicBrainz + Cover Art Archive

    struct MBReleaseGroupResponse: Decodable {
        struct ArtistCredit: Decodable {
            struct Artist: Decodable { let name: String }
            let artist: Artist?
            let name: String?
        }
        struct ReleaseGroup: Decodable {
            let id: String
            let title: String
            let primaryType: String?
            let firstReleaseDate: String?
            let artistCredit: [ArtistCredit]?
            enum CodingKeys: String, CodingKey {
                case id, title
                case primaryType = "primary-type"
                case firstReleaseDate = "first-release-date"
                case artistCredit = "artist-credit"
            }
        }
        let releaseGroups: [ReleaseGroup]
        enum CodingKeys: String, CodingKey {
            case releaseGroups = "release-groups"
        }
    }

    static func parseMusicBrainzAlbum(_ data: Data, matching term: String) -> (id: String, title: String, artist: String?, year: String?, kind: String?)? {
        guard let decoded = try? JSONDecoder().decode(MBReleaseGroupResponse.self, from: data) else { return nil }
        let match = decoded.releaseGroups.first {
            $0.title.compare(term, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        } ?? decoded.releaseGroups.first
        guard let match,
              match.id.range(of: #"^[0-9a-fA-F-]{36}$"#, options: .regularExpression) != nil,
              match.title.compare(term, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame else {
            return nil
        }
        let artist = match.artistCredit?.compactMap { $0.name ?? $0.artist?.name }.first
        let year = match.firstReleaseDate.flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil }
        return (match.id, match.title, artist, year, match.primaryType)
    }

    static func fetchMusicBrainzAlbumCard(_ term: String) async -> Suggestion? {
        var comps = URLComponents(string: "https://musicbrainz.org/ws/2/release-group")!
        comps.queryItems = [
            URLQueryItem(name: "query", value: "releasegroup:\"\(term)\""),
            URLQueryItem(name: "limit", value: "5"),
            URLQueryItem(name: "fmt", value: "json"),
        ]
        guard let url = comps.url, let data = await get(url),
              let match = parseMusicBrainzAlbum(data, matching: term),
              let mbURL = URL(string: "https://musicbrainz.org/release-group/\(match.id)") else { return nil }
        let details = [match.artist, match.kind, match.year].compactMap { $0 }
        var card = linkedCard(match.title, detail: details.isEmpty ? "Album" : details.joined(separator: " · "),
                              url: mbURL, source: "MusicBrainz", icon: "square.stack.fill")
        if let art = await fetchCoverArt(mbid: match.id, source: mbURL, artist: match.artist ?? "") {
            card.answerMeta?.artwork = art.bytes
        }
        return card
    }

    static func musicBrainzAlbumArtwork(for term: String) async -> WikipediaPreview.ImageCredit? {
        let key = "mb:\(term.lowercased())"
        if let cached = await MainActor.run(body: { posterCache[key] }),
           Date().timeIntervalSince(cached.at) < 600 { return cached.credit }
        var comps = URLComponents(string: "https://musicbrainz.org/ws/2/release-group")!
        comps.queryItems = [
            URLQueryItem(name: "query", value: "releasegroup:\"\(term)\""),
            URLQueryItem(name: "limit", value: "5"),
            URLQueryItem(name: "fmt", value: "json"),
        ]
        guard let url = comps.url, let data = await get(url),
              let match = parseMusicBrainzAlbum(data, matching: term),
              let mbURL = URL(string: "https://musicbrainz.org/release-group/\(match.id)"),
              let credit = await fetchCoverArt(mbid: match.id, source: mbURL, artist: match.artist ?? "") else { return nil }
        await storePoster(credit, for: key)
        return credit
    }

    private static func fetchCoverArt(mbid: String, source: URL, artist: String) async -> WikipediaPreview.ImageCredit? {
        guard let caaURL = URL(string: "https://coverartarchive.org/release-group/\(mbid)/front-250") else { return nil }
        return await fetchImageCredit(from: caaURL, source: source, artist: artist,
                                      license: "Cover Art Archive", allowRedirectHostSuffix: "archive.org")
    }

    // MARK: - Open Library Books & ISBN

    private struct OpenLibraryResponse: Decodable {
        struct Doc: Decodable {
            let key: String?
            let title: String?
            let author_name: [String]?
            let first_publish_year: Int?
            let cover_i: Int?
            let number_of_pages_median: Int?
        }
        let docs: [Doc]
    }

    static func parseOpenLibraryBook(_ data: Data, matching query: String) -> (title: String, detail: String, url: URL, coverURL: URL?)? {
        guard let decoded = try? JSONDecoder().decode(OpenLibraryResponse.self, from: data) else { return nil }
        let cleanQuery = query.hasPrefix("isbn:") ? "" : query
        let doc = decoded.docs.first { item in
            guard let key = item.key, key.hasPrefix("/works/") || key.hasPrefix("/books/"),
                  let title = item.title, !title.isEmpty else { return false }
            if cleanQuery.isEmpty { return true }
            return title.compare(cleanQuery, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                || WikipediaPreview.sameTitle(title, cleanQuery)
        } ?? (cleanQuery.isEmpty ? decoded.docs.first : nil)
        guard let doc, let key = doc.key, let title = doc.title,
              key.hasPrefix("/works/") || key.hasPrefix("/books/"),
              let url = URL(string: "https://openlibrary.org\(key)") else { return nil }
        var parts: [String] = []
        if let author = doc.author_name?.first, !author.isEmpty { parts.append(author) }
        if let year = doc.first_publish_year, year > 0 { parts.append(String(year)) }
        if let pages = doc.number_of_pages_median, pages > 0 { parts.append("\(pages) pages") }
        let coverURL = doc.cover_i.flatMap { URL(string: "https://covers.openlibrary.org/b/id/\($0)-M.jpg") }
        return (title, parts.isEmpty ? "Book" : parts.joined(separator: " · "), url, coverURL)
    }

    static func bookCoverArtwork(for title: String) async -> WikipediaPreview.ImageCredit? {
        let key = "ol:\(title.lowercased())"
        if let cached = await MainActor.run(body: { posterCache[key] }),
           Date().timeIntervalSince(cached.at) < 600 { return cached.credit }
        var comps = URLComponents(string: "https://openlibrary.org/search.json")!
        comps.queryItems = [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "fields", value: "key,title,author_name,first_publish_year,cover_i,number_of_pages_median"),
            URLQueryItem(name: "limit", value: "4"),
        ]
        guard let url = comps.url, let data = await get(url),
              let parsed = parseOpenLibraryBook(data, matching: title),
              let coverURL = parsed.coverURL,
              let credit = await fetchImageCredit(from: coverURL, source: parsed.url, license: "Open Library", allowRedirectHostSuffix: "archive.org") else {
            return nil
        }
        await storePoster(credit, for: key)
        return credit
    }

    static func fetchBook(_ query: String, fallbackURL: URL) async -> Suggestion? {
        var comps = URLComponents(string: "https://openlibrary.org/search.json")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "fields", value: "key,title,author_name,first_publish_year,cover_i,number_of_pages_median"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let url = comps.url, let data = await get(url),
              let parsed = parseOpenLibraryBook(data, matching: query) else { return nil }
        var card = linkedCard(parsed.title, detail: parsed.detail, url: parsed.url, source: "Open Library", icon: "book.closed.fill")
        if let coverURL = parsed.coverURL,
           let credit = await fetchImageCredit(from: coverURL, source: parsed.url, license: "Open Library", allowRedirectHostSuffix: "archive.org") {
            card.answerMeta?.artwork = credit.bytes
        }
        return card
    }

    // MARK: - Geocoding (Cached + State Suffix Cleanup) & World Clock

    static func normalizePlaceQuery(_ raw: String) -> (query: String, stateHint: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        if parts.count >= 2, let last = parts.last, last.count == 2, last.allSatisfy(\.isLetter) {
            return (parts.dropLast().joined(separator: " "), last.uppercased())
        }
        return (trimmed, nil)
    }

    static func geocodePlace(_ city: String) async -> GeocodeResponse.Place? {
        let key = city.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let cached = await MainActor.run(body: { geocodeCache[key] }),
           Date().timeIntervalSince(cached.at) < 3600 { return cached.place }

        let (normalized, stateHint) = normalizePlaceQuery(city)
        var geo = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        geo.queryItems = [
            URLQueryItem(name: "name", value: normalized),
            URLQueryItem(name: "count", value: stateHint == nil ? "1" : "6"),
            URLQueryItem(name: "language", value: "en"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let geoURL = geo.url, let geoData = await get(geoURL),
              let results = (try? JSONDecoder().decode(GeocodeResponse.self, from: geoData))?.results,
              !results.isEmpty else {
            await MainActor.run {
                if geocodeCache.count >= 64 { geocodeCache.removeAll() }
                geocodeCache[key] = (Date(), nil)
            }
            return nil
        }

        let chosen: GeocodeResponse.Place?
        if let stateHint {
            chosen = results.first {
                $0.country_code?.uppercased() == "US" && $0.admin1.flatMap(stateAbbrev) == stateHint
            } ?? results.first
        } else {
            chosen = results.first
        }
        await MainActor.run {
            if geocodeCache.count >= 64 { geocodeCache.removeAll() }
            geocodeCache[key] = (Date(), chosen)
        }
        return chosen
    }

    private struct TimezoneResponse: Decodable {
        let timezone: String
        let timezone_abbreviation: String
        let utc_offset_seconds: Int
    }

    static func fetchTime(city: String, url: URL) async -> Suggestion? {
        guard let place = await geocodePlace(city) else { return nil }
        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        comps.queryItems = [
            URLQueryItem(name: "latitude", value: String(place.latitude)),
            URLQueryItem(name: "longitude", value: String(place.longitude)),
            URLQueryItem(name: "timezone", value: "auto")
        ]
        guard let tzURL = comps.url, let data = await get(tzURL),
              let tzInfo = try? JSONDecoder().decode(TimezoneResponse.self, from: data),
              let tz = TimeZone(identifier: tzInfo.timezone) ?? TimeZone(secondsFromGMT: tzInfo.utc_offset_seconds) else {
            return nil
        }

        let now = Date()
        let timeFmt = DateFormatter()
        timeFmt.timeZone = tz
        timeFmt.dateFormat = "h:mm a"
        let dateFmt = DateFormatter()
        dateFmt.timeZone = tz
        dateFmt.dateFormat = "EEE, MMM d"

        let shortRegion = (place.country_code?.uppercased() == "US" ? (place.admin1.flatMap(stateAbbrev) ?? "US") : place.country_code?.uppercased()) ?? ""
        let location = shortRegion.isEmpty ? place.name : "\(place.name), \(shortRegion)"
        let offsetHours = Double(tzInfo.utc_offset_seconds) / 3600.0
        let sign = offsetHours >= 0 ? "+" : ""
        let offsetText = offsetHours.rounded() == offsetHours
            ? "UTC\(sign)\(Int(offsetHours))"
            : String(format: "UTC%@%.1f", sign, offsetHours)
        let detail = "\(dateFmt.string(from: now)) · \(location) · \(tzInfo.timezone_abbreviation) (\(offsetText))"
        return linkedCard(timeFmt.string(from: now), detail: detail, url: url, source: "World Clock", icon: "clock.fill")
    }

    // MARK: - NASA Images (Explicit Queries Only)

    private struct NASASearchResponse: Decodable {
        struct Collection: Decodable {
            struct Item: Decodable {
                struct Datum: Decodable {
                    let title: String?
                    let nasa_id: String?
                    let date_created: String?
                    let center: String?
                }
                struct Link: Decodable {
                    let href: String?
                    let rel: String?
                    let render: String?
                }
                let data: [Datum]?
                let links: [Link]?
            }
            let items: [Item]
        }
        let collection: Collection
    }

    static func fetchNASAImage(_ query: String, fallbackURL: URL) async -> Suggestion? {
        var comps = URLComponents(string: "https://images-api.nasa.gov/search")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "media_type", value: "image"),
            URLQueryItem(name: "page_size", value: "1"),
        ]
        guard let url = comps.url, let data = await get(url),
              let decoded = try? JSONDecoder().decode(NASASearchResponse.self, from: data),
              let item = decoded.collection.items.first,
              let meta = item.data?.first, let title = meta.title, !title.isEmpty else { return nil }
        let thumbURL = item.links?.first(where: { $0.rel == "preview" || $0.render == "image" })?.href.flatMap(URL.init(string:))
        let pageURL = meta.nasa_id.flatMap { URL(string: "https://images.nasa.gov/details/\($0)") } ?? fallbackURL
        let year = meta.date_created.map { String($0.prefix(4)) }
        let detailParts = [meta.center.map { "NASA \($0)" } ?? "NASA", year].compactMap { $0 }
        var card = linkedCard(title, detail: detailParts.joined(separator: " · "), url: pageURL, source: "NASA", icon: "sparkles")
        if let thumbURL, thumbURL.scheme == "https",
           let credit = await fetchImageCredit(from: thumbURL, source: pageURL, license: "Public Domain") {
            card.answerMeta?.artwork = credit.bytes
        }
        return card
    }
}
