import XCTest
@testable import Search

final class QuickAnswerTests: XCTestCase {
    func testNewLiveCardsRequireSpecificSearchIntent() {
        XCTAssertEqual(LiveCards.questionKey(for: "$AAPL"), "quote:AAPL")
        XCTAssertEqual(LiveCards.questionKey(for: "VOO etf"), "quote:VOO")
        XCTAssertEqual(LiveCards.questionKey(for: "nba Celtics next game"), "schedule:nba:celtics")
        XCTAssertEqual(LiveCards.questionKey(for: "Arsenal next match"), "schedule::arsenal")
        XCTAssertEqual(LiveCards.questionKey(for: "Severance TV show"), "md:tvSeason:severance")
        XCTAssertNil(LiveCards.questionKey(for: "docs SwiftUI"))
    }

    func testArithmeticAndPercentages() {
        XCTAssertEqual(QuickAnswer.evaluate("2x2="), .init(answer: "4", detail: "2x2", kind: .math))
        XCTAssertEqual(QuickAnswer.evaluate("2 + 3 X (4 - 1)")?.answer, "11")
        XCTAssertNil(QuickAnswer.evaluate("2x2 lumber"))
        XCTAssertEqual(QuickAnswer.evaluate("24 * 17"), .init(answer: "408", detail: "24 * 17", kind: .math))
        XCTAssertEqual(QuickAnswer.evaluate("(12 + 8) * 3 ="), .init(answer: "60", detail: "(12 + 8) * 3", kind: .math))
        XCTAssertEqual(QuickAnswer.evaluate("18% of 64"), .init(answer: "11.52", detail: "18% of 64", kind: .math))
        XCTAssertEqual(QuickAnswer.evaluate("100 - 20%"), .init(answer: "80", detail: "100 - 20%", kind: .math))
        XCTAssertNil(QuickAnswer.evaluate("42"))
        XCTAssertNil(QuickAnswer.evaluate("10 / 0"))
        XCTAssertNil(QuickAnswer.evaluate("505-555-0199"))
        XCTAssertNil(QuickAnswer.evaluate("12/01/2026"))
    }

    func testUnitConversions() {
        XCTAssertEqual(QuickAnswer.evaluate("72f to c"), .init(answer: "22.22 °C", detail: "72 °F", kind: .conversion))
        XCTAssertEqual(QuickAnswer.evaluate("5 miles in km"), .init(answer: "8.05 km", detail: "5 mi", kind: .conversion))
        XCTAssertEqual(QuickAnswer.evaluate("10 cm in in"), .init(answer: "3.94 in", detail: "10 cm", kind: .conversion))
        XCTAssertEqual(QuickAnswer.evaluate("2 gb to mb"), .init(answer: "2,000 MB", detail: "2 GB", kind: .conversion))
        XCTAssertNil(QuickAnswer.evaluate("pizza near me"))
        XCTAssertNil(QuickAnswer.evaluate("5 kg to miles"))
    }

    func testColorDictionaryTimeAndDates() {
        let color = QuickAnswer.evaluate("#3b82f6")
        XCTAssertEqual(color?.kind, .color)
        XCTAssertEqual(color?.answer, "rgb(59, 130, 246)")
        XCTAssertEqual(color?.detail, "#3B82F6")

        let dict = QuickAnswer.evaluate("define serendipity")
        XCTAssertEqual(dict?.kind, .dictionary)
        XCTAssertEqual(dict?.answer, "serendipity")
        XCTAssertTrue(dict?.detail.contains("noun") == true)

        let fixedNow = Date(timeIntervalSince1970: 1_796_150_400) // Dec 1, 2026 18:40 UTC
        let time = QuickAnswer.evaluate("time in tokyo", now: fixedNow, localTimeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(time?.kind, .time)
        XCTAssertTrue(time?.detail.contains("Tokyo") == true)

        let converted = QuickAnswer.evaluate("3pm est to mst", now: fixedNow)
        XCTAssertEqual(converted?.kind, .time)
        XCTAssertTrue(converted?.answer.hasPrefix("1:00 PM") == true)

        let days = QuickAnswer.evaluate("days until 2026-12-25", now: fixedNow)
        XCTAssertEqual(days?.kind, .date)
    }

    func testCoordinates() {
        let sf = QuickAnswer.evaluate("37.7749, -122.4194")
        XCTAssertEqual(sf?.kind, .coordinate)
        XCTAssertEqual(sf?.answer, "37.7749° N, 122.4194° W")
        XCTAssertEqual(
            sf?.url?.absoluteString,
            "https://www.openstreetmap.org/?mlat=37.7749&mlon=-122.4194#map=15/37.7749/-122.4194"
        )
        XCTAssertEqual(sf?.meta.opensURL, true)

        let spaceSeparated = QuickAnswer.evaluate("37.7749 N 122.4194 W")
        XCTAssertEqual(spaceSeparated?.kind, .coordinate)
        XCTAssertEqual(spaceSeparated?.answer, "37.7749° N, 122.4194° W")
        XCTAssertEqual(spaceSeparated?.url, sf?.url)
        XCTAssertEqual(spaceSeparated?.meta.opensURL, true)

        let compactHemi = QuickAnswer.evaluate("37.7749N, 122.4194W")
        XCTAssertEqual(compactHemi?.answer, "37.7749° N, 122.4194° W")
        XCTAssertEqual(compactHemi?.url, sf?.url)

        let sydney = QuickAnswer.evaluate("33.8688 s, 151.2093 e")
        XCTAssertEqual(sydney?.kind, .coordinate)
        XCTAssertEqual(sydney?.answer, "33.8688° S, 151.2093° E")
        XCTAssertEqual(
            sydney?.url?.absoluteString,
            "https://www.openstreetmap.org/?mlat=-33.8688&mlon=151.2093#map=15/-33.8688/151.2093"
        )
        XCTAssertEqual(sydney?.meta.opensURL, true)

        let southWest = QuickAnswer.evaluate("33.8688 S 70.6693 W")
        XCTAssertEqual(southWest?.answer, "33.8688° S, 70.6693° W")
        XCTAssertEqual(
            southWest?.url?.absoluteString,
            "https://www.openstreetmap.org/?mlat=-33.8688&mlon=-70.6693#map=15/-33.8688/-70.6693"
        )

        // Boundary values remain valid.
        XCTAssertEqual(QuickAnswer.evaluate("-90, 180")?.answer, "90° S, 180° E")
        XCTAssertEqual(QuickAnswer.evaluate("90, -180")?.answer, "90° N, 180° W")

        // Out-of-range coordinates must return nil (and not fall through to math).
        XCTAssertNil(QuickAnswer.evaluate("90.1, 0"))
        XCTAssertNil(QuickAnswer.evaluate("91.0, -122.4194"))
        XCTAssertNil(QuickAnswer.evaluate("-91, -122.4194"))
        XCTAssertNil(QuickAnswer.evaluate("37.7749, 180.1"))
        XCTAssertNil(QuickAnswer.evaluate("37.7749, -181"))

        // Malformed coordinate inputs must be rejected.
        XCTAssertNil(QuickAnswer.evaluate("37.7749,"))
        XCTAssertNil(QuickAnswer.evaluate("37.7749, abc"))
        XCTAssertNil(QuickAnswer.evaluate("37.7749 E, 122.4194 N"))
        XCTAssertNil(QuickAnswer.evaluate("-37.7749 N, 122.4194 W"))
        XCTAssertNil(QuickAnswer.evaluate("37.7749, -122.4194, 10"))
        XCTAssertNil(QuickAnswer.evaluate("1,000"))
        XCTAssertNil(QuickAnswer.evaluate("1, 000"))
        XCTAssertNil(QuickAnswer.evaluate("10 20"))
        XCTAssertNil(QuickAnswer.evaluate("10, 20"))
        XCTAssertNil(QuickAnswer.evaluate("37, 122"))

        // Arithmetic with grouped numbers or subtraction remains unaffected.
        XCTAssertEqual(QuickAnswer.evaluate("1,000 - 200"), .init(answer: "800", detail: "1,000 - 200", kind: .math))
    }

    func testEPSG() {
        let mercator = QuickAnswer.evaluate("EPSG:3857")
        XCTAssertEqual(mercator?.kind, .epsg)
        XCTAssertEqual(mercator?.answer, "EPSG:3857 — Web Mercator")
        XCTAssertFalse(mercator?.detail.isEmpty ?? true)
        XCTAssertNil(mercator?.url)
        XCTAssertEqual(mercator?.meta.opensURL, false)

        let wgs84 = QuickAnswer.evaluate("epsg 4326")
        XCTAssertEqual(wgs84?.kind, .epsg)
        XCTAssertEqual(wgs84?.answer, "EPSG:4326 — WGS 84")

        let nad83 = QuickAnswer.evaluate("epsg:4269")
        XCTAssertEqual(nad83?.kind, .epsg)
        XCTAssertEqual(nad83?.answer, "EPSG:4269 — NAD83")

        let utmNorth = QuickAnswer.evaluate("EPSG:32610")
        XCTAssertEqual(utmNorth?.kind, .epsg)
        XCTAssertEqual(utmNorth?.answer, "EPSG:32610 — WGS 84 / UTM zone 10N")

        let utmSouth = QuickAnswer.evaluate("EPSG 32718")
        XCTAssertEqual(utmSouth?.kind, .epsg)
        XCTAssertEqual(utmSouth?.answer, "EPSG:32718 — WGS 84 / UTM zone 18S")

        XCTAssertNil(QuickAnswer.evaluate("EPSG:999999"))
        XCTAssertNil(QuickAnswer.evaluate("EPSG 12345"))
        XCTAssertNil(QuickAnswer.evaluate("EPSG:"))
    }
}
