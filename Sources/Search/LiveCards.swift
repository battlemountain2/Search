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
        "nhl": ("hockey/nhl", "NHL", "hockey.puck.fill")
    ]

    private enum Intent {
        case currency(amount: Double, from: String, to: String)
        case weather(city: String)
        case sports(league: String, filter: String?)
        case media(term: String, entity: String, label: String, icon: String)

        var key: String {
            switch self {
            case .currency(let amount, let from, let to): return "cur:\(amount):\(from):\(to)"
            case .weather(let city): return "wx:\(city.lowercased())"
            case .sports(let league, let filter): return "sp:\(league):\(filter ?? "")"
            case .media(let term, let entity, _, _): return "md:\(entity):\(term.lowercased())"
            }
        }
    }

    @MainActor private static var fiatCache: [String: (at: Date, rates: [String: Double])] = [:]
    @MainActor private static var cryptoCache: [String: (at: Date, value: Double)] = [:]
    @MainActor private static var cardCache: [String: (at: Date, card: Suggestion)] = [:]

    static func questionKey(for typed: String) -> String? {
        guard EngineSuggest.sendable(typed) else { return nil }
        return parseIntent(typed)?.key
    }

    static func fetch(for typed: String, fallbackSearchURL: URL) async -> Suggestion? {
        guard EngineSuggest.sendable(typed), let intent = parseIntent(typed) else { return nil }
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
        case .sports(let league, let filter):
            fetched = await fetchSports(league: league, filter: filter, fallbackURL: fallbackSearchURL)
        case .media(let term, let entity, let label, let icon):
            fetched = await fetchMedia(term: term, entity: entity, label: label, icon: icon, fallbackURL: fallbackSearchURL)
        }
        if let fetched {
            await storeCachedCard(fetched, for: cacheKey)
        }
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
        return nil
    }

    // MARK: - Fetchers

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
        var geo = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        geo.queryItems = [
            URLQueryItem(name: "name", value: city),
            URLQueryItem(name: "count", value: "1"),
            URLQueryItem(name: "language", value: "en"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let geoURL = geo.url,
              let geoData = await get(geoURL),
              let place = (try? JSONDecoder().decode(GeocodeResponse.self, from: geoData))?.results?.first else { return nil }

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
        var details: [String] = []
        if let artist = item.artistName, !artist.isEmpty { details.append(artist) }
        if let genre = item.primaryGenreName, !genre.isEmpty { details.append(genre) }
        if let date = item.releaseDate, date.count >= 4 { details.append(String(date.prefix(4))) }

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

    private static func get(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.setValue("Search/\(Updater.version) (https://github.com/battlemountain2/Search)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await EngineSuggest.previewSession.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return data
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

    private struct GeocodeResponse: Decodable {
        struct Place: Decodable {
            let name: String
            let latitude: Double
            let longitude: Double
            let country: String?
            let country_code: String?
            let admin1: String?
        }
        let results: [Place]?
    }

    private static func stateAbbrev(_ admin1: String) -> String? {
        let map: [String: String] = [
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
        return map[admin1]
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
            let artworkUrl100: String?
            let trackViewUrl: String?
            let collectionViewUrl: String?
        }
        let results: [Item]
    }
}
