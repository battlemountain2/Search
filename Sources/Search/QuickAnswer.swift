import CoreServices
import Foundation

/// Offline, keyless instant answers for arithmetic, percentages, exact unit
/// conversions, timezones, date differences, CSS hex colors, coordinates,
/// EPSG codes, and macOS Dictionary definitions typed in the address field.
enum QuickAnswer {
    enum Kind: Equatable {
        case math
        case conversion
        case dictionary
        case time
        case date
        case color
        case coordinate
        case epsg
    }

    struct Swatch: Equatable {
        let red: Double
        let green: Double
        let blue: Double
    }

    struct Meta: Equatable {
        let symbolName: String
        let sourceLabel: String
        let swatch: Swatch?
        let multiline: Bool
        var opensURL: Bool = false
        var artwork: Data? = nil
    }

    struct Result: Equatable {
        let answer: String
        let detail: String
        let kind: Kind
        let swatch: Swatch?
        let url: URL?

        init(answer: String, detail: String, kind: Kind, swatch: Swatch? = nil, url: URL? = nil) {
            self.answer = answer
            self.detail = detail
            self.kind = kind
            self.swatch = swatch
            self.url = url
        }

        var meta: Meta {
            switch kind {
            case .math:
                return Meta(symbolName: "equal.square", sourceLabel: "Calculator", swatch: nil, multiline: false)
            case .conversion:
                return Meta(symbolName: "arrow.left.arrow.right.square", sourceLabel: "Converter", swatch: nil, multiline: false)
            case .dictionary:
                return Meta(symbolName: "text.book.closed", sourceLabel: "Dictionary", swatch: nil, multiline: true)
            case .time:
                return Meta(symbolName: "clock", sourceLabel: "World Clock", swatch: nil, multiline: false)
            case .date:
                return Meta(symbolName: "calendar", sourceLabel: "Calendar", swatch: nil, multiline: false)
            case .color:
                return Meta(symbolName: "paintpalette", sourceLabel: "Color", swatch: swatch, multiline: false)
            case .coordinate:
                return Meta(symbolName: "mappin.and.ellipse", sourceLabel: "OpenStreetMap", swatch: nil, multiline: false, opensURL: url != nil)
            case .epsg:
                return Meta(symbolName: "globe", sourceLabel: "EPSG", swatch: nil, multiline: false)
            }
        }
    }

    static func evaluate(_ raw: String, now: Date = Date(), localTimeZone: TimeZone = .current) -> Result? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 120 else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("file://")
            || text.contains("@") {
            return nil
        }

        if let color = evaluateColor(text) { return color }
        if let dictionary = evaluateDictionary(text) { return dictionary }
        if let timeResult = evaluateTime(text, now: now, localTimeZone: localTimeZone) { return timeResult }
        if let dateResult = evaluateDateMath(text, now: now) { return dateResult }
        // Evaluate EPSG and coordinates before arithmetic so comma-separated
        // pairs are never tokenized as grouped numbers or subtractions.
        if let epsg = evaluateEPSG(text) { return epsg }
        switch evaluateCoordinate(text) {
        case .match(let result): return result
        case .outOfRange: return nil
        case .notCoordinate: break
        }

        if text.hasSuffix("=") {
            text = String(text.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return nil }
        if isPhoneOrDateLike(text) { return nil }

        if let conversion = evaluateConversion(text) { return conversion }
        if let percentage = evaluatePercentage(text) { return percentage }
        return evaluateArithmetic(text)
    }

    // MARK: - Guards

    private static let phoneRegex = try! NSRegularExpression(pattern: "^\\+?\\d{1,3}[-.]\\d{3}[-.]\\d{3,4}$|^\\d{3}-\\d{3}-\\d{4}$")
    private static let dateRegex = try! NSRegularExpression(pattern: "^\\d{1,4}/\\d{1,2}/\\d{1,4}$")

    private static func isPhoneOrDateLike(_ text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        if phoneRegex.firstMatch(in: text, range: range) != nil { return true }
        if dateRegex.firstMatch(in: text, range: range) != nil { return true }
        return false
    }

    // MARK: - CSS Hex Colors

    private static let hexColorRegex = try! NSRegularExpression(pattern: "^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$")

    private static func evaluateColor(_ text: String) -> Result? {
        let ns = text as NSString
        guard let match = hexColorRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let rawHex = ns.substring(with: match.range(at: 1))
        let expanded: String
        if rawHex.count == 3 {
            expanded = rawHex.map { "\($0)\($0)" }.joined()
        } else {
            expanded = rawHex
        }
        guard let value = UInt32(expanded, radix: 16) else { return nil }
        let r = Int((value >> 16) & 0xFF)
        let g = Int((value >> 8) & 0xFF)
        let b = Int(value & 0xFF)
        return Result(
            answer: "rgb(\(r), \(g), \(b))",
            detail: "#\(expanded.uppercased())",
            kind: .color,
            swatch: Swatch(red: Double(r) / 255.0, green: Double(g) / 255.0, blue: Double(b) / 255.0)
        )
    }

    // MARK: - Offline Apple Dictionary

    private static let definePrefixRegex = try! NSRegularExpression(
        pattern: "^(?:define|definition\\s+of|meaning\\s+of)\\s+([a-zA-Z][a-zA-Z\\- ]{1,38}[a-zA-Z])$",
        options: [.caseInsensitive]
    )
    private static let defineSuffixRegex = try! NSRegularExpression(
        pattern: "^([a-zA-Z][a-zA-Z\\-]{1,30})\\s+(?:definition|meaning)$",
        options: [.caseInsensitive]
    )

    private static func evaluateDictionary(_ text: String) -> Result? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        let word: String?
        if let match = definePrefixRegex.firstMatch(in: text, range: range) {
            word = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
        } else if let match = defineSuffixRegex.firstMatch(in: text, range: range) {
            word = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
        } else {
            word = nil
        }
        guard let word, word.split(whereSeparator: \.isWhitespace).count <= 2 else { return nil }
        let cfWord = word as CFString
        guard let rawRef = DCSCopyTextDefinition(nil, cfWord, CFRangeMake(0, CFStringGetLength(cfWord))) else {
            return nil
        }
        let raw = rawRef.takeRetainedValue() as String
        guard let cleaned = cleanDictionaryText(raw, headword: word) else { return nil }
        return Result(answer: word.lowercased(), detail: cleaned, kind: .dictionary)
    }

    static func cleanDictionaryText(_ raw: String, headword: String) -> String? {
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }

        // Apple Dictionary starts with: "<word> <syllables> | <ipa> | <pos> <definition>..."
        if let firstPipe = body.firstIndex(of: "|") {
            let afterFirst = body.index(after: firstPipe)
            if let secondPipe = body[afterFirst...].firstIndex(of: "|") {
                body = String(body[body.index(after: secondPipe)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        if body.lowercased().hasPrefix(headword.lowercased() + " ") {
            body = String(body.dropFirst(headword.count)).trimmingCharacters(in: .whitespaces)
        }

        for marker in [". ORIGIN", ". DERIVATIVES", "•"] {
            if let range = body.range(of: marker) {
                body = String(body[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
        }
        if let exampleSplit = body.range(of: ": ") {
            let prefix = String(body[..<exampleSplit.lowerBound]).trimmingCharacters(in: .whitespaces)
            if prefix.count >= 14 { body = prefix }
        }
        body = body.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        if body.count > 170 {
            let cutoff = body.index(body.startIndex, offsetBy: 167)
            if let lastSpace = body[..<cutoff].lastIndex(of: " ") {
                return String(body[..<lastSpace]) + "..."
            }
            return String(body[..<cutoff]) + "..."
        }
        return body
    }

    // MARK: - Timezones & World Clock

    private static let cityTimeZones: [String: String] = [
        "utc": "UTC",
        "gmt": "GMT",
        "est": "America/New_York", "edt": "America/New_York",
        "cst": "America/Chicago", "cdt": "America/Chicago",
        "mst": "America/Denver", "mdt": "America/Denver",
        "pst": "America/Los_Angeles", "pdt": "America/Los_Angeles",
        "akst": "America/Anchorage", "hst": "Pacific/Honolulu",
        "bst": "Europe/London", "cet": "Europe/Berlin",
        "jst": "Asia/Tokyo", "kst": "Asia/Seoul",
        "ist": "Asia/Kolkata", "aest": "Australia/Sydney",
        "albuquerque": "America/Denver", "abq": "America/Denver",
        "denver": "America/Denver", "phoenix": "America/Phoenix",
        "new york": "America/New_York", "nyc": "America/New_York",
        "boston": "America/New_York", "miami": "America/New_York",
        "chicago": "America/Chicago", "dallas": "America/Chicago",
        "austin": "America/Chicago", "houston": "America/Chicago",
        "seattle": "America/Los_Angeles", "sf": "America/Los_Angeles",
        "san francisco": "America/Los_Angeles", "la": "America/Los_Angeles",
        "los angeles": "America/Los_Angeles",
        "toronto": "America/Toronto", "vancouver": "America/Vancouver",
        "mexico city": "America/Mexico_City",
        "london": "Europe/London", "dublin": "Europe/Dublin",
        "paris": "Europe/Paris", "berlin": "Europe/Berlin",
        "madrid": "Europe/Madrid", "rome": "Europe/Rome",
        "amsterdam": "Europe/Amsterdam", "zurich": "Europe/Zurich",
        "dubai": "Asia/Dubai", "mumbai": "Asia/Kolkata",
        "delhi": "Asia/Kolkata", "singapore": "Asia/Singapore",
        "hong kong": "Asia/Hong_Kong", "tokyo": "Asia/Tokyo",
        "seoul": "Asia/Seoul", "beijing": "Asia/Shanghai",
        "sydney": "Australia/Sydney", "melbourne": "Australia/Melbourne",
        "auckland": "Pacific/Auckland", "sao paulo": "America/Sao_Paulo",
    ]

    private static let timeInRegex = try! NSRegularExpression(
        pattern: "^(?:what\\s+time\\s+is\\s+it\\s+in|time\\s+in)\\s+([a-zA-Z ]{2,30})$",
        options: [.caseInsensitive]
    )
    private static let timeConvertRegex = try! NSRegularExpression(
        pattern: "^(\\d{1,2})(?::(\\d{2}))?\\s*(am|pm)?\\s+([a-zA-Z ]{2,20})\\s+(?:to|in)\\s+([a-zA-Z ]{2,20})$",
        options: [.caseInsensitive]
    )

    private static func resolveTimeZone(_ name: String) -> TimeZone? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let id = cityTimeZones[clean], let tz = TimeZone(identifier: id) { return tz }
        return TimeZone(abbreviation: clean.uppercased())
    }

    private static func evaluateTime(_ text: String, now: Date, localTimeZone: TimeZone) -> Result? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)

        if let match = timeInRegex.firstMatch(in: text, range: range) {
            let place = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            guard let targetTZ = resolveTimeZone(place) else { return nil }
            let timeFmt = DateFormatter()
            timeFmt.locale = Locale(identifier: "en_US_POSIX")
            timeFmt.timeZone = targetTZ
            timeFmt.dateFormat = "h:mm a zzz"

            let dayFmt = DateFormatter()
            dayFmt.locale = Locale(identifier: "en_US_POSIX")
            dayFmt.timeZone = targetTZ
            dayFmt.dateFormat = "EEE, MMM d"

            let localDayFmt = DateFormatter()
            localDayFmt.locale = Locale(identifier: "en_US_POSIX")
            localDayFmt.timeZone = localTimeZone
            localDayFmt.dateFormat = "EEE, MMM d"

            let dayNote = dayFmt.string(from: now) == localDayFmt.string(from: now)
                ? "Today"
                : dayFmt.string(from: now)
            return Result(
                answer: timeFmt.string(from: now),
                detail: "\(place.capitalized) · \(dayNote)",
                kind: .time
            )
        }

        if let match = timeConvertRegex.firstMatch(in: text, range: range),
           var hour = Int(ns.substring(with: match.range(at: 1))) {
            let minute = match.range(at: 2).location != NSNotFound ? (Int(ns.substring(with: match.range(at: 2))) ?? 0) : 0
            let ampm = match.range(at: 3).location != NSNotFound ? ns.substring(with: match.range(at: 3)).lowercased() : nil
            let fromPlace = ns.substring(with: match.range(at: 4)).trimmingCharacters(in: .whitespaces)
            let toPlace = ns.substring(with: match.range(at: 5)).trimmingCharacters(in: .whitespaces)
            guard (0...23).contains(hour), (0...59).contains(minute),
                  let fromTZ = resolveTimeZone(fromPlace),
                  let toTZ = resolveTimeZone(toPlace) else { return nil }

            if let ampm {
                guard (1...12).contains(hour) else { return nil }
                if ampm == "pm", hour < 12 { hour += 12 }
                if ampm == "am", hour == 12 { hour = 0 }
            }

            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = fromTZ
            var comps = cal.dateComponents([.year, .month, .day], from: now)
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            guard let instant = cal.date(from: comps) else { return nil }

            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.timeZone = toTZ
            fmt.dateFormat = "h:mm a zzz"

            let srcFmt = DateFormatter()
            srcFmt.locale = Locale(identifier: "en_US_POSIX")
            srcFmt.timeZone = fromTZ
            srcFmt.dateFormat = "h:mm a zzz"

            return Result(
                answer: fmt.string(from: instant),
                detail: srcFmt.string(from: instant),
                kind: .time
            )
        }

        return nil
    }

    // MARK: - Date Difference

    private static let dateMathRegex = try! NSRegularExpression(
        pattern: "^days\\s+(until|to|since)\\s+(.+?)$",
        options: [.caseInsensitive]
    )

    private static func evaluateDateMath(_ text: String, now: Date) -> Result? {
        let ns = text as NSString
        guard let match = dateMathRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let direction = ns.substring(with: match.range(at: 1)).lowercased()
        let rawDate = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)

        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        guard let target = parseFlexibleDate(rawDate, relativeTo: today, preferFuture: direction != "since") else {
            return nil
        }
        let diff = cal.dateComponents([.day], from: today, to: target).day ?? 0
        let count = direction == "since" ? -diff : diff
        guard abs(count) <= 365_000 else { return nil }

        let unit = abs(count) == 1 ? "day" : "days"
        let displayFmt = DateFormatter()
        displayFmt.dateStyle = .medium
        displayFmt.timeStyle = .none

        let label = count >= 0
            ? "\(format(Double(count), maxDecimals: 0) ?? "\(count)") \(unit)"
            : "\(format(Double(-count), maxDecimals: 0) ?? "\(-count)") \(unit) ago"
        return Result(answer: label, detail: displayFmt.string(from: target), kind: .date)
    }

    private static func parseFlexibleDate(_ raw: String, relativeTo today: Date, preferFuture: Bool) -> Date? {
        let cal = Calendar.current
        let currentYear = cal.component(.year, from: today)

        let withYear = ["yyyy-MM-dd", "MM/dd/yyyy", "M/d/yyyy", "MMM d yyyy", "MMMM d yyyy", "MMM d, yyyy", "MMMM d, yyyy"]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = cal.timeZone
        for fmt in withYear {
            formatter.dateFormat = fmt
            if let parsed = formatter.date(from: raw) { return cal.startOfDay(for: parsed) }
        }

        let noYear = ["MMM d", "MMMM d", "M/d", "MM/dd"]
        for fmt in noYear {
            formatter.dateFormat = "\(fmt) yyyy"
            if let parsed = formatter.date(from: "\(raw) \(currentYear)") {
                var day = cal.startOfDay(for: parsed)
                if preferFuture && day < today {
                    day = cal.date(byAdding: .year, value: 1, to: day) ?? day
                } else if !preferFuture && day > today {
                    day = cal.date(byAdding: .year, value: -1, to: day) ?? day
                }
                return day
            }
        }
        return nil
    }

    // MARK: - Coordinates & EPSG

    private enum CoordinateEvaluation {
        case match(Result)
        case outOfRange
        case notCoordinate
    }

    private struct EPSGEntry {
        let name: String
        let description: String
    }

    private static let epsgTable: [Int: EPSGEntry] = [
        4326: EPSGEntry(name: "WGS 84", description: "Geographic CRS · Latitude/longitude degrees on WGS 84 ellipsoid (GPS)"),
        3857: EPSGEntry(name: "Web Mercator", description: "Projected CRS · Spherical Mercator in meters used by web maps"),
        4269: EPSGEntry(name: "NAD83", description: "Geographic CRS · North American Datum 1983 (degrees)"),
        4258: EPSGEntry(name: "ETRS89", description: "Geographic CRS · European Terrestrial Reference System 1989 (degrees)"),
        27700: EPSGEntry(name: "OSGB36 / British National Grid", description: "Projected CRS · Great Britain Ordnance Survey grid (meters)"),
        32610: EPSGEntry(name: "WGS 84 / UTM zone 10N", description: "Projected CRS · Northern hemisphere UTM, 126°W–120°W (meters)"),
        32611: EPSGEntry(name: "WGS 84 / UTM zone 11N", description: "Projected CRS · Northern hemisphere UTM, 120°W–114°W (meters)"),
        32612: EPSGEntry(name: "WGS 84 / UTM zone 12N", description: "Projected CRS · Northern hemisphere UTM, 114°W–108°W (meters)"),
        32613: EPSGEntry(name: "WGS 84 / UTM zone 13N", description: "Projected CRS · Northern hemisphere UTM, 108°W–102°W (meters)"),
        32614: EPSGEntry(name: "WGS 84 / UTM zone 14N", description: "Projected CRS · Northern hemisphere UTM, 102°W–96°W (meters)"),
        32615: EPSGEntry(name: "WGS 84 / UTM zone 15N", description: "Projected CRS · Northern hemisphere UTM, 96°W–90°W (meters)"),
        32616: EPSGEntry(name: "WGS 84 / UTM zone 16N", description: "Projected CRS · Northern hemisphere UTM, 90°W–84°W (meters)"),
        32617: EPSGEntry(name: "WGS 84 / UTM zone 17N", description: "Projected CRS · Northern hemisphere UTM, 84°W–78°W (meters)"),
        32618: EPSGEntry(name: "WGS 84 / UTM zone 18N", description: "Projected CRS · Northern hemisphere UTM, 78°W–72°W (meters)"),
        32619: EPSGEntry(name: "WGS 84 / UTM zone 19N", description: "Projected CRS · Northern hemisphere UTM, 72°W–66°W (meters)"),
        32717: EPSGEntry(name: "WGS 84 / UTM zone 17S", description: "Projected CRS · Southern hemisphere UTM, 84°W–78°W (meters)"),
        32718: EPSGEntry(name: "WGS 84 / UTM zone 18S", description: "Projected CRS · Southern hemisphere UTM, 78°W–72°W (meters)"),
        32719: EPSGEntry(name: "WGS 84 / UTM zone 19S", description: "Projected CRS · Southern hemisphere UTM, 72°W–66°W (meters)"),
    ]

    private static let epsgRegex = try! NSRegularExpression(
        pattern: "^epsg(?::\\s*|\\s+)(\\d{1,6})$",
        options: [.caseInsensitive]
    )

    private static let coordinateTrailingRegex = try! NSRegularExpression(
        pattern: "^([+-]?\\d+(?:\\.\\d+)?)\\s*(°)?\\s*([NSEW])?(\\s*,\\s*|\\s+)([+-]?\\d+(?:\\.\\d+)?)\\s*(°)?\\s*([NSEW])?$",
        options: [.caseInsensitive]
    )

    private static let coordinateLeadingRegex = try! NSRegularExpression(
        pattern: "^([NSEW])\\s*(\\d+(?:\\.\\d+)?)\\s*(°)?(\\s*,\\s*|\\s+)([NSEW])\\s*(\\d+(?:\\.\\d+)?)\\s*(°)?$",
        options: [.caseInsensitive]
    )

    private static func evaluateEPSG(_ text: String) -> Result? {
        let ns = text as NSString
        guard let match = epsgRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let code = Int(ns.substring(with: match.range(at: 1))),
              let entry = epsgTable[code] else {
            return nil
        }
        return Result(
            answer: "EPSG:\(code) — \(entry.name)",
            detail: entry.description,
            kind: .epsg
        )
    }

    private static func evaluateCoordinate(_ text: String) -> CoordinateEvaluation {
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        let lat: Double
        let lon: Double

        if let match = coordinateTrailingRegex.firstMatch(in: text, range: fullRange) {
            let latRaw = ns.substring(with: match.range(at: 1))
            let hasLatDeg = match.range(at: 2).location != NSNotFound
            let latHemi = match.range(at: 3).location != NSNotFound
                ? ns.substring(with: match.range(at: 3)).uppercased()
                : nil
            let separator = ns.substring(with: match.range(at: 4))
            let lonRaw = ns.substring(with: match.range(at: 5))
            let hasLonDeg = match.range(at: 6).location != NSNotFound
            let lonHemi = match.range(at: 7).location != NSNotFound
                ? ns.substring(with: match.range(at: 7)).uppercased()
                : nil

            // Avoid treating plain thousands-separated integers like "1,000" as lat/lon.
            if separator == ",",
               !hasLatDeg, !hasLonDeg,
               latHemi == nil, lonHemi == nil,
               !latRaw.contains("."), !lonRaw.contains("."),
               !latRaw.hasPrefix("+"), !latRaw.hasPrefix("-"),
               !lonRaw.hasPrefix("+"), !lonRaw.hasPrefix("-") {
                return .notCoordinate
            }

            if (latRaw.hasPrefix("+") || latRaw.hasPrefix("-")) && latHemi != nil { return .notCoordinate }
            if (lonRaw.hasPrefix("+") || lonRaw.hasPrefix("-")) && lonHemi != nil { return .notCoordinate }
            if let latHemi, latHemi != "N" && latHemi != "S" { return .notCoordinate }
            if let lonHemi, lonHemi != "E" && lonHemi != "W" { return .notCoordinate }

            guard let rawLat = Double(latRaw), let rawLon = Double(lonRaw) else { return .notCoordinate }
            lat = latHemi == "S" ? -rawLat : rawLat
            lon = lonHemi == "W" ? -rawLon : rawLon
        } else if let match = coordinateLeadingRegex.firstMatch(in: text, range: fullRange) {
            let latHemi = ns.substring(with: match.range(at: 1)).uppercased()
            let latRaw = ns.substring(with: match.range(at: 2))
            let lonHemi = ns.substring(with: match.range(at: 5)).uppercased()
            let lonRaw = ns.substring(with: match.range(at: 6))

            guard (latHemi == "N" || latHemi == "S"),
                  (lonHemi == "E" || lonHemi == "W"),
                  let rawLat = Double(latRaw),
                  let rawLon = Double(lonRaw) else {
                return .notCoordinate
            }
            lat = latHemi == "S" ? -rawLat : rawLat
            lon = lonHemi == "W" ? -rawLon : rawLon
        } else {
            return .notCoordinate
        }

        guard lat.isFinite, lon.isFinite,
              (-90.0...90.0).contains(lat),
              (-180.0...180.0).contains(lon) else {
            return .outOfRange
        }

        let normalizedLat = abs(lat) < 1e-12 ? 0.0 : lat
        let normalizedLon = abs(lon) < 1e-12 ? 0.0 : lon
        guard let latAbs = formatCoordinateValue(abs(normalizedLat)),
              let lonAbs = formatCoordinateValue(abs(normalizedLon)),
              let latSigned = formatCoordinateValue(normalizedLat),
              let lonSigned = formatCoordinateValue(normalizedLon) else {
            return .notCoordinate
        }

        let latDir = normalizedLat >= 0 ? "N" : "S"
        let lonDir = normalizedLon >= 0 ? "E" : "W"

        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.openstreetmap.org"
        components.path = "/"
        components.queryItems = [
            URLQueryItem(name: "mlat", value: latSigned),
            URLQueryItem(name: "mlon", value: lonSigned),
        ]
        components.fragment = "map=15/\(latSigned)/\(lonSigned)"

        return .match(Result(
            answer: "\(latAbs)° \(latDir), \(lonAbs)° \(lonDir)",
            detail: "\(latSigned), \(lonSigned) · Open in OpenStreetMap",
            kind: .coordinate,
            url: components.url
        ))
    }

    private static func formatCoordinateValue(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        let snapped = abs(value) < 1e-12 ? 0.0 : (value * 1_000_000).rounded() / 1_000_000
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 6
        formatter.minimumFractionDigits = 0
        return formatter.string(from: NSNumber(value: snapped == 0 ? 0.0 : snapped))
    }

    // MARK: - Percentages

    private static let percentOfRegex = try! NSRegularExpression(
        pattern: "^([-+]?[\\d,]+(?:\\.\\d+)?)\\s*%\\s+of\\s+([-+]?[\\d,]+(?:\\.\\d+)?)$",
        options: [.caseInsensitive]
    )
    private static let percentDeltaRegex = try! NSRegularExpression(
        pattern: "^([-+]?[\\d,]+(?:\\.\\d+)?)\\s*([+-])\\s*([-+]?[\\d,]+(?:\\.\\d+)?)\\s*%$"
    )

    private static func evaluatePercentage(_ text: String) -> Result? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)

        if let match = percentOfRegex.firstMatch(in: text, range: range),
           let pct = parseNumber(ns.substring(with: match.range(at: 1))),
           let base = parseNumber(ns.substring(with: match.range(at: 2))) {
            let value = (pct / 100.0) * base
            guard let formatted = format(value) else { return nil }
            return Result(answer: formatted, detail: "\(ns.substring(with: match.range(at: 1)))% of \(ns.substring(with: match.range(at: 2)))", kind: .math)
        }

        if let match = percentDeltaRegex.firstMatch(in: text, range: range),
           let base = parseNumber(ns.substring(with: match.range(at: 1))),
           let pct = parseNumber(ns.substring(with: match.range(at: 3))) {
            let op = ns.substring(with: match.range(at: 2))
            let delta = base * (pct / 100.0)
            let value = op == "+" ? base + delta : base - delta
            guard let formatted = format(value) else { return nil }
            return Result(answer: formatted, detail: "\(ns.substring(with: match.range(at: 1))) \(op) \(ns.substring(with: match.range(at: 3)))%", kind: .math)
        }

        return nil
    }

    // MARK: - Unit conversions

    private enum Dimension {
        case temperature
        case length
        case mass
        case volume
        case speed
        case data
        case time
    }

    private enum Scale {
        case factor(Double)
        case temperature(toBase: (Double) -> Double, fromBase: (Double) -> Double)
    }

    private struct Unit {
        let dimension: Dimension
        let symbol: String
        let scale: Scale

        init(_ dimension: Dimension, _ symbol: String, factor: Double) {
            self.dimension = dimension
            self.symbol = symbol
            self.scale = .factor(factor)
        }

        init(_ dimension: Dimension, _ symbol: String, toBase: @escaping (Double) -> Double, fromBase: @escaping (Double) -> Double) {
            self.dimension = dimension
            self.symbol = symbol
            self.scale = .temperature(toBase: toBase, fromBase: fromBase)
        }

        func convert(_ value: Double, to target: Unit) -> Double? {
            guard dimension == target.dimension else { return nil }
            switch (scale, target.scale) {
            case (.factor(let a), .factor(let b)):
                return value * a / b
            case (.temperature(let toK, _), .temperature(_, let fromK)):
                return fromK(toK(value))
            default:
                return nil
            }
        }
    }

    private static let unitAliases: [String: Unit] = {
        let c = Unit(.temperature, "°C", toBase: { $0 + 273.15 }, fromBase: { $0 - 273.15 })
        let f = Unit(.temperature, "°F", toBase: { ($0 - 32.0) * 5.0 / 9.0 + 273.15 }, fromBase: { ($0 - 273.15) * 9.0 / 5.0 + 32.0 })
        let k = Unit(.temperature, "K", toBase: { $0 }, fromBase: { $0 })

        let mm = Unit(.length, "mm", factor: 0.001)
        let cm = Unit(.length, "cm", factor: 0.01)
        let m = Unit(.length, "m", factor: 1.0)
        let km = Unit(.length, "km", factor: 1000.0)
        let inch = Unit(.length, "in", factor: 0.0254)
        let ft = Unit(.length, "ft", factor: 0.3048)
        let yd = Unit(.length, "yd", factor: 0.9144)
        let mi = Unit(.length, "mi", factor: 1609.344)

        let mg = Unit(.mass, "mg", factor: 0.001)
        let g = Unit(.mass, "g", factor: 1.0)
        let kg = Unit(.mass, "kg", factor: 1000.0)
        let oz = Unit(.mass, "oz", factor: 28.349523125)
        let lb = Unit(.mass, "lb", factor: 453.59237)

        let ml = Unit(.volume, "mL", factor: 1.0)
        let l = Unit(.volume, "L", factor: 1000.0)
        let tsp = Unit(.volume, "tsp", factor: 4.92892159375)
        let tbsp = Unit(.volume, "tbsp", factor: 14.78676478125)
        let floz = Unit(.volume, "fl oz", factor: 29.5735295625)
        let cup = Unit(.volume, "cups", factor: 236.5882365)
        let pt = Unit(.volume, "pt", factor: 473.176473)
        let qt = Unit(.volume, "qt", factor: 946.352946)
        let gal = Unit(.volume, "gal", factor: 3785.411784)

        let msSpeed = Unit(.speed, "m/s", factor: 1.0)
        let kmh = Unit(.speed, "km/h", factor: 1000.0 / 3600.0)
        let mph = Unit(.speed, "mph", factor: 1609.344 / 3600.0)
        let knot = Unit(.speed, "knots", factor: 1852.0 / 3600.0)

        let byte = Unit(.data, "B", factor: 1.0)
        let kb = Unit(.data, "KB", factor: 1_000.0)
        let mb = Unit(.data, "MB", factor: 1_000_000.0)
        let gb = Unit(.data, "GB", factor: 1_000_000_000.0)
        let tb = Unit(.data, "TB", factor: 1_000_000_000_000.0)
        let kib = Unit(.data, "KiB", factor: 1024.0)
        let mib = Unit(.data, "MiB", factor: 1_048_576.0)
        let gib = Unit(.data, "GiB", factor: 1_073_741_824.0)
        let tib = Unit(.data, "TiB", factor: 1_099_511_627_776.0)

        let ms = Unit(.time, "ms", factor: 0.001)
        let sec = Unit(.time, "s", factor: 1.0)
        let minute = Unit(.time, "min", factor: 60.0)
        let hr = Unit(.time, "hr", factor: 3600.0)
        let day = Unit(.time, "days", factor: 86_400.0)
        let wk = Unit(.time, "weeks", factor: 604_800.0)

        return [
            "c": c, "°c": c, "deg c": c, "celsius": c,
            "f": f, "°f": f, "deg f": f, "fahrenheit": f,
            "k": k, "kelvin": k,

            "mm": mm, "millimeter": mm, "millimeters": mm, "millimetre": mm, "millimetres": mm,
            "cm": cm, "centimeter": cm, "centimeters": cm, "centimetre": cm, "centimetres": cm,
            "m": m, "meter": m, "meters": m, "metre": m, "metres": m,
            "km": km, "kilometer": km, "kilometers": km, "kilometre": km, "kilometres": km,
            "in": inch, "inch": inch, "inches": inch,
            "ft": ft, "foot": ft, "feet": ft,
            "yd": yd, "yard": yd, "yards": yd,
            "mi": mi, "mile": mi, "miles": mi,

            "mg": mg, "milligram": mg, "milligrams": mg,
            "g": g, "gram": g, "grams": g,
            "kg": kg, "kilogram": kg, "kilograms": kg,
            "oz": oz, "ounce": oz, "ounces": oz,
            "lb": lb, "lbs": lb, "pound": lb, "pounds": lb,

            "ml": ml, "milliliter": ml, "milliliters": ml, "millilitre": ml, "millilitres": ml,
            "l": l, "liter": l, "liters": l, "litre": l, "litres": l,
            "tsp": tsp, "teaspoon": tsp, "teaspoons": tsp,
            "tbsp": tbsp, "tablespoon": tbsp, "tablespoons": tbsp,
            "fl oz": floz, "floz": floz,
            "cup": cup, "cups": cup,
            "pt": pt, "pint": pt, "pints": pt,
            "qt": qt, "quart": qt, "quarts": qt,
            "gal": gal, "gallon": gal, "gallons": gal,

            "m/s": msSpeed, "mps": msSpeed,
            "km/h": kmh, "kmh": kmh, "kph": kmh,
            "mph": mph,
            "kt": knot, "kts": knot, "knot": knot, "knots": knot,

            "b": byte, "byte": byte, "bytes": byte,
            "kb": kb, "mb": mb, "gb": gb, "tb": tb,
            "kib": kib, "mib": mib, "gib": gib, "tib": tib,

            "ms": ms, "millisecond": ms, "milliseconds": ms,
            "s": sec, "sec": sec, "secs": sec, "second": sec, "seconds": sec,
            "min": minute, "mins": minute, "minute": minute, "minutes": minute,
            "h": hr, "hr": hr, "hrs": hr, "hour": hr, "hours": hr,
            "d": day, "day": day, "days": day,
            "wk": wk, "wks": wk, "week": wk, "weeks": wk,
        ]
    }()

    private static let conversionRegex = try! NSRegularExpression(
        pattern: "^([-+]?[\\d,]+(?:\\.\\d+)?)\\s*(.+?)\\s+(?:to|in)\\s+(.+?)$",
        options: [.caseInsensitive]
    )

    private static func normalizeUnit(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "°\\s*", with: "°", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    private static func evaluateConversion(_ text: String) -> Result? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = conversionRegex.firstMatch(in: text, range: range),
              let number = parseNumber(ns.substring(with: match.range(at: 1))) else { return nil }

        let fromRaw = normalizeUnit(ns.substring(with: match.range(at: 2)))
        let toRaw = normalizeUnit(ns.substring(with: match.range(at: 3)))
        guard let from = unitAliases[fromRaw], let to = unitAliases[toRaw],
              from.symbol != to.symbol,
              let converted = from.convert(number, to: to),
              let formattedNumber = format(converted, maxDecimals: abs(converted) >= 1 ? 2 : 4),
              let inputFormatted = format(number) else { return nil }

        return Result(
            answer: "\(formattedNumber) \(to.symbol)",
            detail: "\(inputFormatted) \(from.symbol)",
            kind: .conversion
        )
    }

    // MARK: - Arithmetic parser

    private enum Token: Equatable {
        case number(Double)
        case op(Character)
        case leftParen
        case rightParen
    }

    private static func evaluateArithmetic(_ text: String) -> Result? {
        guard let (tokens, hasBinaryOperator) = tokenize(text), hasBinaryOperator else { return nil }
        var parser = Parser(tokens: tokens)
        guard let value = parser.parseExpression(), parser.isAtEnd,
              let formatted = format(value) else { return nil }
        return Result(answer: formatted, detail: text, kind: .math)
    }

    private static func tokenize(_ text: String) -> ([Token], Bool)? {
        var tokens: [Token] = []
        var hasBinaryOperator = false
        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            if ch.isWhitespace {
                index = text.index(after: index)
                continue
            }
            if ch.isNumber || ch == "." {
                var end = index
                while end < text.endIndex && (text[end].isNumber || text[end] == "." || text[end] == ",") {
                    end = text.index(after: end)
                }
                guard let number = parseNumber(String(text[index..<end])) else { return nil }
                tokens.append(.number(number))
                index = end
                continue
            }
            switch ch {
            case "+", "-", "*", "/", "^":
                if case .number = tokens.last { hasBinaryOperator = true }
                else if case .rightParen = tokens.last { hasBinaryOperator = true }
                tokens.append(.op(ch))
            case "×", "x", "X":
                hasBinaryOperator = true
                tokens.append(.op("*"))
            case "÷":
                hasBinaryOperator = true
                tokens.append(.op("/"))
            case "(":
                tokens.append(.leftParen)
            case ")":
                tokens.append(.rightParen)
            default:
                return nil
            }
            index = text.index(after: index)
        }
        return (tokens, hasBinaryOperator)
    }

    private struct Parser {
        let tokens: [Token]
        var cursor = 0

        var isAtEnd: Bool { cursor >= tokens.count }

        mutating func parseExpression() -> Double? {
            guard var left = parseTerm() else { return nil }
            while cursor < tokens.count, case .op(let op) = tokens[cursor], op == "+" || op == "-" {
                cursor += 1
                guard let right = parseTerm() else { return nil }
                left = op == "+" ? left + right : left - right
            }
            return left
        }

        mutating func parseTerm() -> Double? {
            guard var left = parsePower() else { return nil }
            while cursor < tokens.count, case .op(let op) = tokens[cursor], op == "*" || op == "/" {
                cursor += 1
                guard let right = parsePower() else { return nil }
                if op == "/" {
                    guard abs(right) > 1e-15 else { return nil }
                    left /= right
                } else {
                    left *= right
                }
            }
            return left
        }

        mutating func parsePower() -> Double? {
            guard let base = parseUnary() else { return nil }
            if cursor < tokens.count, case .op("^") = tokens[cursor] {
                cursor += 1
                guard let exponent = parsePower() else { return nil }
                return pow(base, exponent)
            }
            return base
        }

        mutating func parseUnary() -> Double? {
            if cursor < tokens.count, case .op(let op) = tokens[cursor], op == "+" || op == "-" {
                cursor += 1
                guard let value = parseUnary() else { return nil }
                return op == "-" ? -value : value
            }
            return parsePrimary()
        }

        mutating func parsePrimary() -> Double? {
            guard cursor < tokens.count else { return nil }
            switch tokens[cursor] {
            case .number(let value):
                cursor += 1
                return value
            case .leftParen:
                cursor += 1
                guard let value = parseExpression(), cursor < tokens.count, tokens[cursor] == .rightParen else {
                    return nil
                }
                cursor += 1
                return value
            default:
                return nil
            }
        }
    }

    // MARK: - Helpers

    private static func parseNumber(_ raw: String) -> Double? {
        let clean = raw.replacingOccurrences(of: ",", with: "")
        guard !clean.isEmpty, clean.filter({ $0 == "." }).count <= 1 else { return nil }
        return Double(clean)
    }

    private static func format(_ value: Double, maxDecimals: Int = 6) -> String? {
        guard value.isFinite else { return nil }
        let snapped: Double
        if abs(value) < 1e-12 {
            snapped = 0
        } else {
            let rounded = (value * 1_000_000).rounded() / 1_000_000
            snapped = abs(value - rounded) < 1e-11 ? rounded : value
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = true
        formatter.maximumFractionDigits = maxDecimals
        formatter.minimumFractionDigits = 0
        return formatter.string(from: NSNumber(value: snapped))
    }
}
