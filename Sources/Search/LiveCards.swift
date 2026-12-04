import Foundation

/// Keyless live search cards for Weather (Open-Meteo), Currency & Crypto
/// (ExchangeRate / CoinGecko), Sports & UFC fight cards (ESPN public
/// scoreboards), and Movies/Music/Shows/Podcasts (Apple iTunes Search).
enum LiveCards {
    private static let coinIDs: [String: (id: String, symbol: String)] = [
        "btc": ("bitcoin", "BTC"), "bitcoin": ("bitcoin", "BTC"),
        "eth": ("ethereum", "ETH"), "ethereum": ("ethereum", "ETH"),
        "sol": ("solana", "SOL"), "solana": ("solana", "SOL"),
        "doge": ("dogecoin", "DOGE"), "dogecoin": ("dogecoin", "DOGE"),
        "xrp": ("ripple", "XRP"),
        "ada": ("cardano", "ADA"), "cardano": ("cardano", "ADA"),
        "ltc": ("litecoin", "LTC"), "litecoin": ("litecoin", "LTC"),
        "avax": ("avalanche-2", "AVAX")
    ]

    private static let currencyAliases: [String: String] = [
        "usd": "usd", "dollar": "usd", "dollars": "usd", "buck": "usd", "bucks": "usd",
        "eur": "eur", "euro": "eur", "euros": "eur",
        "gbp": "gbp", "pound": "gbp", "pounds": "gbp", "quid": "gbp",
        "jpy": "jpy", "yen": "jpy", "yens": "jpy",
        "mxn": "mxn", "peso": "mxn", "pesos": "mxn",
        "cad": "cad", "aud": "aud", "chf": "chf", "franc": "chf", "francs": "chf",
        "cny": "cny", "yuan": "cny", "rmb": "cny", "renminbi": "cny",
        "inr": "inr", "rupee": "inr", "rupees": "inr",
        "brl": "brl", "real": "brl", "reais": "brl",
        "krw": "krw", "won": "krw",
        "nzd": "nzd", "sek": "sek", "nok": "nok", "dkk": "dkk", "pln": "pln",
        "try": "try", "hkd": "hkd", "sgd": "sgd", "zar": "zar", "aed": "aed",
        "php": "php", "thb": "thb", "twd": "twd", "ils": "ils", "cop": "cop", "clp": "clp"
    ]

    private static let sportEndpoints: [String: (path: String, label: String, icon: String)] = [
        "ufc": ("mma/ufc", "UFC", "figure.boxing"),
        "nba": ("basketball/nba", "NBA", "basketball.fill"),
        "nfl": ("football/nfl", "NFL", "football.fill"),
        "mlb": ("baseball/mlb", "MLB", "baseball.fill"),
        "nhl": ("hockey/nhl", "NHL", "hockey.puck.fill"),
        "mls": ("soccer/usa.1", "MLS", "soccerball"),
        "epl": ("soccer/eng.1", "Premier League", "soccerball"),
        "laliga": ("soccer/esp.1", "La Liga", "soccerball"),
        "bundesliga": ("soccer/ger.1", "Bundesliga", "soccerball")
    ]

    enum Intent {
        case currency(amount: Double, from: String, to: String)
        case weather(city: String)
        case timezone(city: String)
        case quote(String)
        case schedule(String, league: String?)
        case sports(league: String, filter: String?)
        case media(term: String, entity: String, label: String, icon: String)
        case book(String)
        case nasaImage(String)

        var key: String {
            switch self {
            case .currency(let amount, let from, let to): return "cur:\(amount):\(from):\(to)"
            case .quote(let symbol): return "quote:\(symbol)"
            case .schedule(let team, let league): return "schedule:\(league ?? ""):\(team)"
            case .weather(let city): return "wx:\(city.lowercased())"
            case .timezone(let city): return "tz:\(city.lowercased())"
            case .sports(let league, let filter): return "sp:\(league):\(filter ?? "")"
            case .media(let term, let entity, _, _): return "md:\(entity):\(term.lowercased())"
            case .book(let query): return "book:\(query.lowercased())"
            case .nasaImage(let query): return "nasa:\(query.lowercased())"
            }
        }
    }

    @MainActor private static var fiatCache: [String: (at: Date, rates: [String: Double])] = [:]
    @MainActor private static var cryptoCache: [String: (at: Date, value: Double)] = [:]
    @MainActor private static var cardCache: [String: (at: Date, card: Suggestion)] = [:]

    static func questionKey(for typed: String) -> String? {
        allowedIntent(for: typed)?.key
    }

    static func fetch(for typed: String, fallbackSearchURL: URL) async -> Suggestion? {
        guard let intent = allowedIntent(for: typed) else { return nil }
        let cacheKey = intent.key
        if let cached = await cachedCard(for: cacheKey, fallbackURL: fallbackSearchURL) {
            return cached
        }
        let fetched: Suggestion?
        switch intent {
        case .currency(let amount, let from, let to):
            fetched = await fetchCurrency(amount: amount, from: from, to: to, url: fallbackSearchURL)
        case .weather(let city):
            fetched = await fetchWeather(city: city, url: fallbackSearchURL)
        case .timezone(let city):
            fetched = await fetchTime(city: city, url: fallbackSearchURL)
        case .sports(let league, let filter):
            fetched = await fetchSports(league: league, filter: filter, fallbackURL: fallbackSearchURL)
        case .quote(let symbol):
            fetched = await fetchQuote(symbol)
        case .schedule(let team, let league):
            fetched = await fetchSchedule(team, league: league, fallback: fallbackSearchURL)
        case .media(let term, let entity, let label, let icon):
            if entity == "tvSeason", let show = await fetchShow(term) {
                fetched = show
            } else {
                let media = await fetchMedia(term: term, entity: entity, label: label, icon: icon, fallbackURL: fallbackSearchURL)
                if let media {
                    fetched = media
                } else if entity == "movie" {
                    fetched = await fetchMovieMetadata(term)
                } else if entity == "album" {
                    fetched = await fetchMusicBrainzAlbumCard(term)
                } else {
                    fetched = nil
                }
            }
        case .book(let query):
            fetched = await fetchBook(query, fallbackURL: fallbackSearchURL)
        case .nasaImage(let query):
            fetched = await fetchNASAImage(query, fallbackURL: fallbackSearchURL)
        }
        if let fetched, case .timezone = intent { return fetched }
        if let fetched { await storeCachedCard(fetched, for: cacheKey) }
        return fetched
    }

    @MainActor
    private static func cachedCard(for key: String, fallbackURL: URL) -> Suggestion? {
        guard let entry = cardCache[key], Date().timeIntervalSince(entry.at) < 180 else { return nil }
        let card = entry.card
        if card.kind == .answer && card.answerMeta?.opensURL != true {
            return card
        }
        return Suggestion(
            key: card.key,
            title: card.title,
            url: card.url.host == fallbackURL.host ? fallbackURL : card.url,
            kind: card.kind,
            tab: card.tab,
            pinned: card.pinned,
            switchesToTab: card.switchesToTab,
            previewImage: card.previewImage,
            answerMeta: card.answerMeta
        )
    }

    @MainActor
    private static func storeCachedCard(_ card: Suggestion, for key: String) {
        if cardCache.count >= 64 { cardCache.removeAll() }
        cardCache[key] = (Date(), card)
    }

    // MARK: - Intent Parsing

    private static let currencyRegex = try! NSRegularExpression(
        pattern: "^(?:convert\\s+|how much is\\s+)?(?:([0-9]+(?:[.,][0-9]+)?)\\s*)?([a-z]{2,15})\\s+(?:to|in|into)\\s+([a-z]{2,15})$",
        options: .caseInsensitive
    )

    private static func normalizeCurrency(_ token: String) -> String? {
        let low = token.lowercased()
        if let fiat = currencyAliases[low] { return fiat }
        if coinIDs[low] != nil { return low }
        return nil
    }

    private static func allowedIntent(for typed: String) -> Intent? {
        if let isbn = explicitISBN(typed) { return .book("isbn:\(isbn)") }
        guard EngineSuggest.sendable(typed) else { return nil }
        return parseIntent(typed)
    }

    private static func parseIntent(_ raw: String) -> Intent? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = trimmed.lowercased()
        guard trimmed.count >= 3, !low.contains("://"), !low.contains("/") else { return nil }

        // 1. Currency & Crypto ("usd to yen", "100 usd to mxn", "1 btc in usd")
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        if let m = currencyRegex.firstMatch(in: trimmed, range: range),
           let fromRange = Range(m.range(at: 2), in: trimmed),
           let toRange = Range(m.range(at: 3), in: trimmed),
           let from = normalizeCurrency(String(trimmed[fromRange])),
           let to = normalizeCurrency(String(trimmed[toRange])),
           from != to {
            let amount: Double
            if let numRange = Range(m.range(at: 1), in: trimmed),
               let parsed = Double(trimmed[numRange].replacingOccurrences(of: ",", with: "")) {
                amount = parsed
            } else {
                amount = 1
            }
            return .currency(amount: amount, from: from, to: to)
        }

        // 2. Weather ("weather albuquerque", "tokyo weather", "forecast austin")
        for prefix in ["weather in ", "weather ", "forecast in ", "forecast "] {
            if low.hasPrefix(prefix) {
                let city = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if city.count >= 2 && city.count <= 60 { return .weather(city: city) }
            }
        }
        if low.hasSuffix(" weather") || low.hasSuffix(" forecast") {
            let suffixCount = low.hasSuffix(" weather") ? " weather".count : " forecast".count
            let city = String(trimmed.dropLast(suffixCount)).trimmingCharacters(in: .whitespaces)
            if city.count >= 2 && city.count <= 60 { return .weather(city: city) }
        }

        // 3. Sports & UFC ("ufc", "ufc 315", "ufc tonight", "nba scores", "nfl")
        let words = low.split(whereSeparator: \.isWhitespace).map(String.init)
        let quoteKeywords = ["stock", "etf", "quote"]
        var quote: String?
        if words.count == 1, low.hasPrefix("$") { quote = String(low.dropFirst()) }
        if words.count == 2, quoteKeywords.contains(words[0]) { quote = words[1] }
        if words.count == 2, quoteKeywords.contains(words[1]) { quote = words[0] }
        if let quote, quote.range(of: #"^[a-z][a-z0-9.-]{0,9}$"#, options: .regularExpression) != nil {
            return .quote(quote.uppercased())
        }

        for suffix in [" next game", " next match", " next fixture"] where low.hasSuffix(suffix) {
            var parts = low.dropLast(suffix.count).split(whereSeparator: \.isWhitespace).map(String.init)
            let league = parts.first.flatMap { sportEndpoints[$0] != nil && $0 != "ufc" ? $0 : nil }
            if league != nil { parts.removeFirst() }
            let team = parts.joined(separator: " ")
            if team.count >= 2, team.count <= 55 { return .schedule(team, league: league) }
        }

        if let first = words.first, sportEndpoints[first] != nil {
            if words.count == 1 { return .sports(league: first, filter: nil) }
            let rest = Set(words.dropFirst())
            let sportsWords: Set<String> = ["tonight", "today", "card", "schedule", "scores", "score", "games", "live", "next", "fight", "fights"]
            if !rest.isDisjoint(with: sportsWords) {
                return .sports(league: first, filter: nil)
            }
            if first == "ufc", words.count == 2, words[1].allSatisfy(\.isNumber) {
                return .sports(league: first, filter: words[1])
            }
        }

        // 4. Music, Movies, TV Shows & Podcasts ("album gnx", "movie interstellar", "show severance")
        let mediaNoise: Set<String> = ["watch", "free", "download", "stream", "torrent", "reddit", "meaning", "lyrics", "trailer"]
        if words.contains(where: mediaNoise.contains) { return nil }
        let mediaPrefixes: [(prefix: String, entity: String, label: String, icon: String)] = [
            ("movie ", "movie", "Movie", "film.fill"),
            ("film ", "movie", "Movie", "film.fill"),
            ("album ", "album", "Album", "square.stack.fill"),
            ("song ", "musicTrack", "Music", "music.note"),
            ("track ", "musicTrack", "Music", "music.note"),
            ("tv ", "tvSeason", "TV Show", "tv.fill"),
            ("show ", "tvSeason", "TV Show", "tv.fill"),
            ("podcast ", "podcast", "Podcast", "mic.fill")
        ]
        for entry in mediaPrefixes where low.hasPrefix(entry.prefix) {
            let term = String(trimmed.dropFirst(entry.prefix.count)).trimmingCharacters(in: .whitespaces)
            if term.count >= 2 {
                return .media(term: term, entity: entry.entity, label: entry.label, icon: entry.icon)
            }
        }
        let mediaSuffixes: [(suffix: String, entity: String, label: String, icon: String)] = [
            (" movie", "movie", "Movie", "film.fill"),
            (" tv show", "tvSeason", "TV Show", "tv.fill"),
            (" album", "album", "Album", "square.stack.fill"),
            (" soundtrack", "album", "Album", "square.stack.fill"),
            (" song", "musicTrack", "Music", "music.note"),
            (" podcast", "podcast", "Podcast", "mic.fill")
        ]
        for entry in mediaSuffixes where low.hasSuffix(entry.suffix) && words.count >= 2 {
            let term = String(trimmed.dropLast(entry.suffix.count)).trimmingCharacters(in: .whitespaces)
            if term.count >= 2 {
                return .media(term: term, entity: entry.entity, label: entry.label, icon: entry.icon)
            }
        }

        // 5. Local Time, Books & ISBN, Space Imagery
        if let extra = parseExpandedIntent(trimmed: trimmed, low: low, words: words) {
            return extra
        }
        return nil
    }

    // MARK: - Fetchers

    private struct MarketChart: Decodable {
        struct Chart: Decodable {
            struct Result: Decodable {
                struct Meta: Decodable {
                    let currency: String
                    let instrumentType: String
                    let regularMarketPrice: Double
                    let regularMarketTime: TimeInterval
                }
                let meta: Meta
            }
            let result: [Result]?
        }
        let chart: Chart
    }

    private static func fetchQuote(_ symbol: String) async -> Suggestion? {
        guard let chart = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(symbol)?interval=1d&range=1d"),
              let data = await get(chart),
              let quote = (try? JSONDecoder().decode(MarketChart.self, from: data))?.chart.result?.first?.meta,
              ["EQUITY", "ETF"].contains(quote.instrumentType), quote.regularMarketPrice.isFinite,
              quote.regularMarketTime.isFinite, quote.regularMarketTime > 0,
              let link = URL(string: "https://finance.yahoo.com/quote/\(symbol)/") else { return nil }
        let price = quote.regularMarketPrice.formatted(.currency(code: quote.currency))
        let asOf = Date(timeIntervalSince1970: quote.regularMarketTime).formatted(date: .abbreviated, time: .shortened)
        return linkedCard("\(symbol) · \(price)", detail: "Market quote as of \(asOf)", url: link,
                          source: "Yahoo Finance", icon: "chart.line.uptrend.xyaxis")
    }

    private struct Team: Decodable {
        let id: String
        let abbreviation: String?
        let displayName: String
        let shortDisplayName: String?
        let name: String?

        func matches(_ query: String) -> Bool {
            [displayName, shortDisplayName, name, abbreviation].compactMap { $0 }
                .contains { $0.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        }
    }

    private struct TeamDirectory: Decodable {
        struct Sport: Decodable {
            struct League: Decodable {
                struct Entry: Decodable { let team: Team }
                let teams: [Entry]?
            }
            let leagues: [League]
        }
        let sports: [Sport]
    }

    @MainActor private static var teamCache: [String: (at: Date, teams: [Team])] = [:]

    @MainActor private static func teams(in league: String) async -> [Team] {
        if let entry = teamCache[league], Date().timeIntervalSince(entry.at) < 86_400 { return entry.teams }
        guard let path = sportEndpoints[league]?.path,
              let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(path)/teams?limit=100"),
              let data = await get(url),
              let directory = try? JSONDecoder().decode(TeamDirectory.self, from: data) else { return [] }
        let teams = directory.sports.flatMap { $0.leagues.flatMap { ($0.teams ?? []).map(\.team) } }
        if !teams.isEmpty { teamCache[league] = (Date(), teams) }
        return teams
    }

    private struct TeamSchedule: Decodable {
        struct Event: Decodable {
            struct Competition: Decodable {
                struct Status: Decodable {
                    struct State: Decodable { let state: String }
                    let type: State
                }
                let status: Status?
                let timeValid: Bool?
            }
            struct Link: Decodable { let href: URL }
            let name: String
            let date: String
            let timeValid: Bool?
            let competitions: [Competition]
            let links: [Link]?
        }
        let events: [Event]
    }

    private static func fetchSchedule(_ name: String, league: String?, fallback: URL) async -> Suggestion? {
        let leagues = league.map { [$0] } ?? ["nba", "nfl", "mlb", "nhl", "epl", "mls", "laliga", "bundesliga"]
        let matches = await withTaskGroup(of: [(String, Team)].self) { group in
            for key in leagues {
                group.addTask { await teams(in: key).filter { $0.matches(name) }.map { (key, $0) } }
            }
            var result: [(String, Team)] = []
            for await teams in group { result += teams }
            return result
        }
        guard matches.count == 1, let (key, team) = matches.first, let meta = sportEndpoints[key],
              !team.id.isEmpty, team.id.allSatisfy(\.isNumber),
              // Soccer schedules otherwise return completed matches only.
              let url = URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(meta.path)/teams/\(team.id)/schedule?fixture=true"),
              let data = await get(url),
              let schedule = try? JSONDecoder().decode(TeamSchedule.self, from: data) else { return nil }
        let formatter = ISO8601DateFormatter()
        let now = Date()
        let upcoming = schedule.events.compactMap { event -> (TeamSchedule.Event, Date)? in
            let stamp = event.date.count == 17 && event.date.hasSuffix("Z") ? String(event.date.dropLast()) + ":00Z" : event.date
            guard event.competitions.first?.status?.type.state == "pre",
                  let date = formatter.date(from: stamp), date > now else { return nil }
            return (event, date)
        }
        guard let (event, date) = upcoming.min(by: { $0.1 < $1.1 }) else { return nil }
        let hasTime = event.timeValid ?? event.competitions.first?.timeValid ?? true
        let detail = date.formatted(date: .abbreviated, time: hasTime ? .shortened : .omitted)
        let link = event.links?.first { $0.href.scheme == "https" }?.href ?? fallback
        return linkedCard(event.name, detail: detail, url: link, source: "ESPN · \(meta.label)", icon: meta.icon)
    }

    struct TVShow: Decodable {
        struct Artwork: Decodable { let medium: URL? }
        struct Named: Decodable { let name: String? }
        struct Episode: Decodable {
            let season: Int?
            let number: Int?
            let name: String?
            let airdate: String?
        }
        struct Embedded: Decodable { let nextepisode: Episode? }
        let id: Int
        let name: String
        let url: URL
        let status: String?
        let genres: [String]?
        let premiered: String?
        let averageRuntime: Int?
        let runtime: Int?
        let network: Named?
        let webChannel: Named?
        let image: Artwork?
        let _embedded: Embedded?
    }

    @MainActor static var tvShowCache: [String: (at: Date, show: TVShow?)] = [:]
    @MainActor private static var tvSeasonsCache: [Int: (at: Date, seasons: [TVSeason])] = [:]
    @MainActor static var posterCache: [String: (at: Date, credit: WikipediaPreview.ImageCredit?)] = [:]

    private static func exactShow(_ term: String) async -> TVShow? {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let cached = await MainActor.run(body: { tvShowCache[key] }),
           Date().timeIntervalSince(cached.at) < 600 { return cached.show }
        var components = URLComponents(string: "https://api.tvmaze.com/singlesearch/shows")!
        components.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "embed", value: "nextepisode"),
        ]
        guard let url = components.url, let (data, status) = await getWithStatus(url) else { return nil }
        let show: TVShow? = if status == 200,
            let decoded = try? JSONDecoder().decode(TVShow.self, from: data),
            decoded.name.compare(term, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame,
            decoded.url.scheme == "https", decoded.url.host == "www.tvmaze.com" {
            decoded
        } else { nil }
        if status == 200 || status == 404 {
            await MainActor.run {
                if tvShowCache.count >= 64 { tvShowCache.removeAll() }
                tvShowCache[key] = (Date(), show)
            }
        }
        return show
    }

    private static func fetchShow(_ term: String) async -> Suggestion? {
        guard let show = await exactShow(term) else { return nil }
        return await buildShowCard(show)
    }

    private struct TVSeason: Decodable {
        struct Artwork: Decodable { let medium: URL? }
        let number: Int
        let url: URL?
        let image: Artwork?
    }

    static func parseSeasonQuery(_ text: String) -> (show: String, number: Int)? {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count >= 3, words.dropLast().last?.lowercased() == "season",
              let number = words.last.flatMap({ Int($0) }), number > 0 else { return nil }
        return (words.dropLast(2).joined(separator: " "), number)
    }

    static func isSeasonQuery(_ text: String) -> Bool {
        parseSeasonQuery(text) != nil
    }

    static func seasonArtwork(for text: String) async -> WikipediaPreview.ImageCredit? {
        guard let parsed = parseSeasonQuery(text) else { return nil }
        let cacheKey = "season:\(parsed.show.lowercased()):\(parsed.number)"
        if let cached = await MainActor.run(body: { posterCache[cacheKey] }),
           Date().timeIntervalSince(cached.at) < 600 { return cached.credit }
        guard let show = await exactShow(parsed.show) else { return nil }
        let seasons: [TVSeason]
        if let cachedSeasons = await MainActor.run(body: { tvSeasonsCache[show.id] }),
           Date().timeIntervalSince(cachedSeasons.at) < 600 {
            seasons = cachedSeasons.seasons
        } else {
            guard let url = URL(string: "https://api.tvmaze.com/shows/\(show.id)/seasons"),
                  let (data, status) = await getWithStatus(url) else { return nil }
            let decoded = status == 200 ? ((try? JSONDecoder().decode([TVSeason].self, from: data)) ?? []) : []
            if status == 200 || status == 404 {
                await MainActor.run {
                    if tvSeasonsCache.count >= 48 { tvSeasonsCache.removeAll() }
                    tvSeasonsCache[show.id] = (Date(), decoded)
                }
            }
            seasons = decoded
        }
        guard let season = seasons.first(where: { $0.number == parsed.number }),
              let credit = await verifiedSeasonCredit(season, showPosterURL: show.image?.medium) else {
            return nil
        }
        await storePoster(credit, for: cacheKey)
        return credit
    }

    /// Requires a distinct season image and refuses a show-wide poster masquerading as season art.
    static func verifiedSeasonCredit(from seasonsData: Data, number: Int, showPosterURL: URL? = nil) -> (imageURL: URL, source: URL)? {
        guard let seasons = try? JSONDecoder().decode([TVSeason].self, from: seasonsData),
              let season = seasons.first(where: { $0.number == number }),
              let source = season.url, source.scheme == "https", source.host == "www.tvmaze.com",
              let image = season.image?.medium, image.scheme == "https", image.host == "static.tvmaze.com",
              image != showPosterURL else { return nil }
        return (image, source)
    }

    private static func verifiedSeasonCredit(_ season: TVSeason, showPosterURL: URL?) async -> WikipediaPreview.ImageCredit? {
        guard let source = season.url, source.scheme == "https", source.host == "www.tvmaze.com",
              let image = season.image?.medium, image.scheme == "https", image.host == "static.tvmaze.com",
              image != showPosterURL else { return nil }
        return await fetchImageCredit(from: image, source: source)
    }

    static func showPosterArtwork(for term: String) async -> WikipediaPreview.ImageCredit? {
        let key = "show:\(term.lowercased())"
        if let cached = await MainActor.run(body: { posterCache[key] }),
           Date().timeIntervalSince(cached.at) < 600 { return cached.credit }
        guard let show = await exactShow(term),
              let image = show.image?.medium, image.scheme == "https", image.host == "static.tvmaze.com" else {
            return nil
        }
        guard let credit = await fetchImageCredit(from: image, source: show.url) else { return nil }
        await storePoster(credit, for: key)
        return credit
    }

    static func mediaPosterArtwork(for term: String, entity: String) async -> WikipediaPreview.ImageCredit? {
        let key = "itunes:\(entity):\(term.lowercased())"
        if let cached = await MainActor.run(body: { posterCache[key] }),
           Date().timeIntervalSince(cached.at) < 600 { return cached.credit }
        var parts = URLComponents(string: "https://itunes.apple.com/search")!
        parts.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: entity),
            URLQueryItem(name: "limit", value: "3"),
            URLQueryItem(name: "country", value: "US")
        ]
        guard let url = parts.url, let (data, status) = await getWithStatus(url), status == 200,
              let items = (try? JSONDecoder().decode(ITunesResponse.self, from: data))?.results else {
            return entity == "album" ? await musicBrainzAlbumArtwork(for: term) : nil
        }
        guard let match = items.first(where: { item in
            let title = item.trackName ?? item.collectionName ?? ""
            return title.compare(term, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }),
              let artRaw = match.artworkUrl100, let artURL = URL(string: artRaw), artURL.scheme == "https",
              let link = match.trackViewUrl.flatMap(URL.init(string:)) ?? match.collectionViewUrl.flatMap(URL.init(string:)),
              link.scheme == "https",
              let credit = await fetchImageCredit(from: artURL, source: link, artist: match.artistName ?? "", license: "Apple Media") else {
            return entity == "album" ? await musicBrainzAlbumArtwork(for: term) : nil
        }
        await storePoster(credit, for: key)
        return credit
    }

    static func fetchImageCredit(from imageURL: URL, source: URL,
                                 artist: String = "", license: String = "",
                                 allowRedirectHostSuffix: String? = nil) async -> WikipediaPreview.ImageCredit? {
        guard !Task.isCancelled else { return nil }
        var request = URLRequest(url: imageURL, timeoutInterval: 3)
        request.setValue("image/jpeg,image/png,image/webp", forHTTPHeaderField: "Accept")
        let session = allowRedirectHostSuffix.map { EngineSuggest.previewImageSession(archive: $0) } ?? EngineSuggest.previewSession
        let limit = 256 * 1024
        guard let (stream, response) = try? await session.bytes(for: request),
              let reply = response as? HTTPURLResponse, reply.statusCode == 200,
              reply.url?.scheme == "https", reply.expectedContentLength <= Int64(limit),
              let finalHost = reply.url?.host?.lowercased(),
              finalHost == imageURL.host?.lowercased()
                || (allowRedirectHostSuffix.map { finalHost == $0 || finalHost.hasSuffix("." + $0) } ?? false),
              ["image/jpeg", "image/png", "image/webp"].contains(reply.mimeType ?? "") else { return nil }
        var bytes = Data()
        do {
            for try await byte in stream {
                guard bytes.count < limit else { return nil }
                bytes.append(byte)
            }
        } catch { return nil }
        return WikipediaPreview.ImageCredit(
            bytes: bytes, artist: artist, license: license, licenseURL: nil,
            source: source, originalSource: imageURL
        )
    }

    @MainActor
    static func storePoster(_ credit: WikipediaPreview.ImageCredit, for key: String) {
        if posterCache.count >= 48 { posterCache.removeAll() }
        posterCache[key] = (Date(), credit)
    }

    private struct FilmSearch: Decodable {
        struct Entry: Decodable {
            let id: String
            let label: String
            let description: String?
        }
        let search: [Entry]
    }

    private static func fetchMovieMetadata(_ term: String) async -> Suggestion? {
        var query = URLComponents(string: "https://www.wikidata.org/w/api.php")!
        query.queryItems = [
            .init(name: "action", value: "wbsearchentities"), .init(name: "search", value: term),
            .init(name: "language", value: "en"), .init(name: "limit", value: "8"),
            .init(name: "format", value: "json")
        ]
        guard let url = query.url, let data = await get(url),
              let search = try? JSONDecoder().decode(FilmSearch.self, from: data) else { return nil }
        let matches = search.search.filter {
            let description = $0.description?.lowercased() ?? ""
            return $0.label.compare(term, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame &&
                description.range(of: #"\b(film|movie)\b"#, options: .regularExpression) != nil
        }
        guard matches.count == 1, let film = matches.first,
              film.id.range(of: #"^Q[0-9]+$"#, options: .regularExpression) != nil,
              let details = URL(string: "https://www.wikidata.org/wiki/Special:EntityData/\(film.id).json"),
              let raw = await get(details),
              let json = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              let entities = json["entities"] as? [String: [String: Any]],
              let claims = entities[film.id]?["claims"] as? [String: [[String: Any]]],
              let link = URL(string: "https://www.wikidata.org/wiki/\(film.id)") else { return nil }
        func values(_ key: String) -> [[String: Any]] {
            (claims[key] ?? []).compactMap { claim in
                guard claim["rank"] as? String != "deprecated",
                      let snak = claim["mainsnak"] as? [String: Any],
                      let raw = snak["datavalue"] as? [String: Any] else { return nil }
                return raw["value"] as? [String: Any]
            }
        }
        let dates = values("P577").compactMap { value -> String? in
            guard let stamp = value["time"] as? String, stamp.hasPrefix("+"),
                  let precision = value["precision"] as? Int, precision >= 9 else { return nil }
            return String(stamp.dropFirst().prefix(precision >= 11 ? 10 : 4))
        }
        let duration = values("P2047").compactMap { value -> Int? in
            guard let amount = (value["amount"] as? String).flatMap(Double.init),
                  let unit = value["unit"] as? String else { return nil }
            let minutes: Double
            switch unit.split(separator: "/").last {
            case "Q7727": minutes = amount
            case "Q25235": minutes = amount * 60
            case "Q11574": minutes = amount / 60
            default: return nil
            }
            return minutes >= 1 && minutes < 1_500 ? Int(minutes.rounded()) : nil
        }.first
        let directorID = values("P57").compactMap { $0["id"] as? String }.first
        let directorName = directorID != nil ? await fetchWikidataLabel(id: directorID!) : nil
        let poster = await mediaPosterArtwork(for: film.label, entity: "movie")
        let detail = [directorName, dates.min().map { "Released \($0)" }, duration.map { "\($0) min" }].compactMap { $0 }
        if detail.isEmpty { return nil }
        var card = linkedCard(film.label, detail: detail.joined(separator: " · "), url: link, source: "Wikidata · Film", icon: "film.fill")
        if let poster { card.answerMeta?.artwork = poster.bytes }
        return card
    }

    static func linkedCard(_ title: String, detail: String, url: URL, source: String, icon: String) -> Suggestion {
        var card = Suggestion(key: title, title: detail, url: url, kind: .answer)
        card.answerMeta = .init(symbolName: icon, sourceLabel: source, swatch: nil, multiline: false, opensURL: true)
        return card
    }

    private static func fetchCurrency(amount: Double, from: String, to: String, url: URL) async -> Suggestion? {
        let rate: Double?
        let fromLabel = coinIDs[from]?.symbol ?? from.uppercased()
        let toLabel = coinIDs[to]?.symbol ?? to.uppercased()

        if coinIDs[from] == nil, coinIDs[to] == nil {
            rate = await fiatRate(from: from.uppercased(), to: to.uppercased())
        } else if let coin = coinIDs[from], coinIDs[to] == nil {
            rate = await cryptoPrice(coinID: coin.id, vsCurrency: to)
        } else if coinIDs[from] == nil, let coin = coinIDs[to] {
            if let usdPerCoin = await cryptoPrice(coinID: coin.id, vsCurrency: from), usdPerCoin > 0 {
                rate = 1.0 / usdPerCoin
            } else {
                rate = nil
            }
        } else if let cFrom = coinIDs[from], let cTo = coinIDs[to] {
            async let pFrom = cryptoPrice(coinID: cFrom.id, vsCurrency: "usd")
            async let pTo = cryptoPrice(coinID: cTo.id, vsCurrency: "usd")
            if let a = await pFrom, let b = await pTo, b > 0 { rate = a / b } else { rate = nil }
        } else {
            rate = nil
        }

        guard let rate else { return nil }
        let converted = amount * rate
        let formattedOut = formatAmount(converted)
        let formattedIn = formatAmount(amount)
        let answer = "\(formattedOut) \(toLabel)"
        let detail = "\(formattedIn) \(fromLabel) = \(answer) · Live rate"
        var s = Suggestion(key: answer, title: detail, url: url, kind: .answer)
        s.answerMeta = QuickAnswer.Meta(
            symbolName: "dollarsign.arrow.circlepath",
            sourceLabel: "Currency",
            swatch: nil,
            multiline: false,
            opensURL: false
        )
        return s
    }

    @MainActor
    private static func fiatRate(from: String, to: String) async -> Double? {
        if let cached = fiatCache[from], Date().timeIntervalSince(cached.at) < 900, let r = cached.rates[to] {
            return r
        }
        guard let url = URL(string: "https://open.er-api.com/v6/latest/\(from)"),
              let data = await get(url),
              let decoded = try? JSONDecoder().decode(ExchangeResponse.self, from: data),
              decoded.result == "success" else { return nil }
        fiatCache[from] = (Date(), decoded.rates)
        return decoded.rates[to]
    }

    @MainActor
    private static func cryptoPrice(coinID: String, vsCurrency: String) async -> Double? {
        let key = "\(coinID):\(vsCurrency)"
        if let cached = cryptoCache[key], Date().timeIntervalSince(cached.at) < 300 {
            return cached.value
        }
        guard let url = URL(string: "https://api.coingecko.com/api/v3/simple/price?ids=\(coinID)&vs_currencies=\(vsCurrency)"),
              let data = await get(url),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let coinDict = raw[coinID] as? [String: Any],
              let value = coinDict[vsCurrency] as? Double else { return nil }
        cryptoCache[key] = (Date(), value)
        return value
    }

    private static func fetchWeather(city: String, url: URL) async -> Suggestion? {
        guard let place = await geocodePlace(city) else { return nil }

        var wx = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        wx.queryItems = [
            URLQueryItem(name: "latitude", value: String(place.latitude)),
            URLQueryItem(name: "longitude", value: String(place.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,wind_speed_10m"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "temperature_unit", value: "fahrenheit"),
            URLQueryItem(name: "wind_speed_unit", value: "mph"),
            URLQueryItem(name: "timezone", value: "auto")
        ]
        guard let wxURL = wx.url,
              let wxData = await get(wxURL),
              let forecast = try? JSONDecoder().decode(ForecastResponse.self, from: wxData) else { return nil }

        let tempF = Int(forecast.current.temperature_2m.rounded())
        let tempC = Int(((forecast.current.temperature_2m - 32) * 5 / 9).rounded())
        let (condition, icon) = weatherCondition(code: forecast.current.weather_code)
        let shortRegion = (place.country_code?.uppercased() == "US" ? (place.admin1.flatMap(stateAbbrev) ?? "US") : place.country_code?.uppercased()) ?? ""
        let location = shortRegion.isEmpty ? place.name : "\(place.name), \(shortRegion)"
        var parts = ["\(tempC)°C"]
        if let hi = forecast.daily.temperature_2m_max.first, let lo = forecast.daily.temperature_2m_min.first {
            parts.append("H \(Int(hi.rounded()))° / L \(Int(lo.rounded()))°")
        }
        parts.append("Wind \(Int(forecast.current.wind_speed_10m.rounded())) mph")

        var s = Suggestion(key: "\(tempF)°F · \(condition) · \(location)", title: parts.joined(separator: " · "), url: url, kind: .answer)
        s.answerMeta = QuickAnswer.Meta(symbolName: icon, sourceLabel: "Weather", swatch: nil, multiline: false, opensURL: true)
        return s
    }

    private static func fetchSports(league: String, filter: String?, fallbackURL: URL) async -> Suggestion? {
        guard let meta = sportEndpoints[league],
              let endpoint = URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(meta.path)/scoreboard"),
              let data = await get(endpoint),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let events = root["events"] as? [[String: Any]], !events.isEmpty else { return nil }

        let chosen: [String: Any]?
        if let filter {
            chosen = events.first { ($0["name"] as? String ?? "").lowercased().contains(filter) || ($0["shortName"] as? String ?? "").lowercased().contains(filter) }
        } else {
            chosen = events.first { eventState($0) == "in" }
                ?? events.first { eventState($0) == "pre" }
                ?? events.first
        }
        guard let event = chosen else { return nil }

        let name = (event["shortName"] as? String) ?? (event["name"] as? String) ?? meta.label
        let status = (((event["status"] as? [String: Any])?["type"] as? [String: Any])?["shortDetail"] as? String) ?? ""
        let linkURL = (((event["links"] as? [[String: Any]])?.first?["href"] as? String).flatMap(URL.init(string:))) ?? fallbackURL

        var headline = name
        var subtitleParts: [String] = []
        if league != "ufc",
           let comp = (event["competitions"] as? [[String: Any]])?.first,
           let competitors = comp["competitors"] as? [[String: Any]],
           competitors.count == 2 {
            let away = competitors.first { ($0["homeAway"] as? String) == "away" } ?? competitors[0]
            let home = competitors.first { ($0["homeAway"] as? String) == "home" } ?? competitors[1]
            let awayName = ((away["team"] as? [String: Any])?["shortDisplayName"] as? String) ?? ""
            let homeName = ((home["team"] as? [String: Any])?["shortDisplayName"] as? String) ?? ""
            let awayScore = away["score"] as? String ?? ""
            let homeScore = home["score"] as? String ?? ""
            if eventState(event) != "pre", !awayName.isEmpty, !homeName.isEmpty, !awayScore.isEmpty {
                headline = "\(awayName) \(awayScore) - \(homeScore) \(homeName)"
            } else if !awayName.isEmpty, !homeName.isEmpty {
                headline = "\(awayName) at \(homeName)"
            }
        }
        if !status.isEmpty { subtitleParts.append(status) }
        if events.count > 1 { subtitleParts.append("\(events.count) events") }

        var s = Suggestion(
            key: headline,
            title: subtitleParts.isEmpty ? meta.label : subtitleParts.joined(separator: " · "),
            url: linkURL,
            kind: .answer
        )
        s.answerMeta = QuickAnswer.Meta(symbolName: meta.icon, sourceLabel: meta.label, swatch: nil, multiline: false, opensURL: true)
        return s
    }

    private static func fetchMedia(term: String, entity: String, label: String, icon: String, fallbackURL: URL) async -> Suggestion? {
        var parts = URLComponents(string: "https://itunes.apple.com/search")!
        parts.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: entity),
            URLQueryItem(name: "limit", value: "1"),
            URLQueryItem(name: "country", value: "US")
        ]
        guard let url = parts.url,
              let data = await get(url),
              let item = (try? JSONDecoder().decode(ITunesResponse.self, from: data))?.results.first else { return nil }

        let title = item.trackName ?? item.collectionName ?? term
        if entity == "movie" {
            guard title.compare(term, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame,
                  item.releaseDate != nil || item.trackTimeMillis != nil else { return nil }
        }
        var details: [String] = []
        if let artist = item.artistName, !artist.isEmpty { details.append(artist) }
        if let genre = item.primaryGenreName, !genre.isEmpty { details.append(genre) }
        if let date = item.releaseDate, date.count >= 4 {
            details.append(entity == "movie" && date.count >= 10 ? String(date.prefix(10)) : String(date.prefix(4)))
        }
        if entity == "movie", let duration = item.trackTimeMillis, duration >= 60_000 {
            details.append("\(duration / 60_000) min")
        }

        let artworkData: Data?
        if let artRaw = item.artworkUrl100, let artURL = URL(string: artRaw), artURL.scheme == "https" {
            artworkData = await get(artURL)
        } else {
            artworkData = nil
        }

        let targetURL = item.trackViewUrl.flatMap(URL.init(string:))
            ?? item.collectionViewUrl.flatMap(URL.init(string:))
            ?? fallbackURL
        var s = Suggestion(key: title, title: details.joined(separator: " · "), url: targetURL, kind: .answer)
        s.answerMeta = QuickAnswer.Meta(
            symbolName: icon,
            sourceLabel: label,
            swatch: nil,
            multiline: false,
            opensURL: true,
            artwork: artworkData
        )
        return s
    }

    // MARK: - Helpers

    static func get(_ url: URL) async -> Data? {
        guard let (data, status) = await getWithStatus(url), status == 200 else { return nil }
        return data
    }

    static func getWithStatus(_ url: URL) async -> (Data, Int)? {
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("Search/\(Updater.version) (https://github.com/battlemountain2/Search)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await EngineSuggest.previewSession.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return (data, http.statusCode)
    }

    private static func eventState(_ event: [String: Any]) -> String {
        ((event["status"] as? [String: Any])?["type"] as? [String: Any])?["state"] as? String ?? ""
    }

    private static func formatAmount(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = abs(value) >= 100 ? 2 : (abs(value) >= 1 ? 3 : 6)
        formatter.minimumFractionDigits = abs(value) >= 1 && value.rounded() != value ? 2 : 0
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    private static func weatherCondition(code: Int) -> (String, String) {
        switch code {
        case 0: return ("Clear", "sun.max.fill")
        case 1, 2: return ("Partly cloudy", "cloud.sun.fill")
        case 3: return ("Overcast", "cloud.fill")
        case 45, 48: return ("Fog", "cloud.fog.fill")
        case 51, 53, 55, 61, 63, 65, 80, 81, 82: return ("Rain", "cloud.rain.fill")
        case 71, 73, 75, 77, 85, 86: return ("Snow", "snowflake")
        case 95, 96, 99: return ("Thunderstorm", "cloud.bolt.rain.fill")
        default: return ("Cloudy", "cloud.fill")
        }
    }

    private struct ExchangeResponse: Decodable {
        let result: String
        let rates: [String: Double]
    }

    struct GeocodeResponse: Decodable {
        struct Place: Decodable {
            let name: String
            let latitude: Double
            let longitude: Double
            let country: String?
            let country_code: String?
            let admin1: String?
            let timezone: String?
        }
        let results: [Place]?
    }

    private static let stateAbbreviations: [String: String] = [
        "Alabama": "AL", "Alaska": "AK", "Arizona": "AZ", "Arkansas": "AR", "California": "CA",
        "Colorado": "CO", "Connecticut": "CT", "Delaware": "DE", "Florida": "FL", "Georgia": "GA",
        "Hawaii": "HI", "Idaho": "ID", "Illinois": "IL", "Indiana": "IN", "Iowa": "IA",
        "Kansas": "KS", "Kentucky": "KY", "Louisiana": "LA", "Maine": "ME", "Maryland": "MD",
        "Massachusetts": "MA", "Michigan": "MI", "Minnesota": "MN", "Mississippi": "MS", "Missouri": "MO",
        "Montana": "MT", "Nebraska": "NE", "Nevada": "NV", "New Hampshire": "NH", "New Jersey": "NJ",
        "New Mexico": "NM", "New York": "NY", "North Carolina": "NC", "North Dakota": "ND", "Ohio": "OH",
        "Oklahoma": "OK", "Oregon": "OR", "Pennsylvania": "PA", "Rhode Island": "RI", "South Carolina": "SC",
        "South Dakota": "SD", "Tennessee": "TN", "Texas": "TX", "Utah": "UT", "Vermont": "VT",
        "Virginia": "VA", "Washington": "WA", "West Virginia": "WV", "Wisconsin": "WI", "Wyoming": "WY"
    ]

    static func stateAbbrev(_ admin1: String) -> String? {
        stateAbbreviations[admin1]
    }

    static func isUSStateAbbreviation(_ candidate: String) -> Bool {
        stateAbbreviations.values.contains(candidate)
    }

    private struct ForecastResponse: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let weather_code: Int
            let wind_speed_10m: Double
        }
        struct Daily: Decodable {
            let temperature_2m_max: [Double]
            let temperature_2m_min: [Double]
        }
        let current: Current
        let daily: Daily
    }

    private struct ITunesResponse: Decodable {
        struct Item: Decodable {
            let trackName: String?
            let collectionName: String?
            let artistName: String?
            let primaryGenreName: String?
            let releaseDate: String?
            let trackTimeMillis: Int?
            let artworkUrl100: String?
            let trackViewUrl: String?
            let collectionViewUrl: String?
        }
        let results: [Item]
    }
}
