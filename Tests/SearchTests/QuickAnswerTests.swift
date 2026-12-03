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
}
