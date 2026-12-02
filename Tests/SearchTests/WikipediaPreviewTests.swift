import AppKit
import XCTest
@testable import Search

@MainActor
final class WikipediaPreviewTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testOnlyPlainSearchesProduceAQuestion() throws {
        let question = try XCTUnwrap(WikipediaPreview.question(for: "  compass rose  "))
        let parts = try XCTUnwrap(URLComponents(url: question, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "https")
        XCTAssertEqual(parts.host, "en.wikipedia.org")
        XCTAssertEqual(parts.path, "/w/rest.php/v1/search/page")
        XCTAssertEqual(parts.queryItems?.first(where: { $0.name == "q" })?.value, "compass rose")

        for input in ["", "ab", "https://example.org", "see /private/name", "contact me@example.org", "123456"] {
            XCTAssertNil(WikipediaPreview.question(for: input), input)
        }
    }

    func testPreviewUsesArticleTitleAndDescription() throws {
        let answer = #"{"pages":[{"key":"Compass_rose","title":"Compass rose","description":"Figure showing compass directions"}]}"#
        let offer = try XCTUnwrap(WikipediaPreview.parse(Data(answer.utf8), matching: "compass rose")).offer
        XCTAssertEqual(offer.key, "Compass rose")
        XCTAssertEqual(offer.title, "Figure showing compass directions")
        XCTAssertEqual(offer.url.absoluteString, "https://en.wikipedia.org/wiki/Compass_rose")
        XCTAssertEqual(offer.kind, .wikipedia)
        XCTAssertFalse(offer.kind.isPlace, "the article must not become an automatic top hit")
        XCTAssertNil(WikipediaPreview.parse(Data(#"{"pages":[]}"#.utf8), matching: "compass rose"))
    }

    func testOnlyClearTopicsReceivePreviews() throws {
        let data = Data(#"""
        {"pages":[
          {"key":"LeBron_James","title":"LeBron James","description":"American basketball player (born 1984)",
           "thumbnail":{"url":"//thumb.wikimedia.org/wikipedia/commons/thumb/7/7a/LeBron.jpg/60px-LeBron.jpg?utm_source=wiki"}},
          {"key":"Lebrón","title":"Lebrón","description":"Surname list"}
        ]}
        """#.utf8)
        XCTAssertNil(WikipediaPreview.parse(data, matching: "LeBron trade rumors"))
        let match = try XCTUnwrap(WikipediaPreview.parse(data, matching: "lebron"))
        XCTAssertEqual(match.offer.key, "LeBron James")
        let prefixMatch = try XCTUnwrap(WikipediaPreview.parse(data, matching: "lebron jame"))
        XCTAssertEqual(prefixMatch.offer.key, "LeBron James")
        XCTAssertEqual(match.thumbnail?.filename, "LeBron.jpg")

        let mma = Data(#"""
        {"pages":[
          {"key":"Khabib_Nurmagomedov","title":"Khabib Nurmagomedov","description":"Russian mixed martial artist (born 1988)",
           "excerpt":"Khabib Abdulmanapovich Nurmagomedov is a Russian former MMA fighter.",
           "thumbnail":{"url":"//thumb.wikimedia.org/wikipedia/commons/thumb/1/1a/Khabib.jpg/60px-Khabib.jpg"}},
          {"key":"Khabib","title":"Khabib","description":"Name list","thumbnail":null}
        ]}
        """#.utf8)
        XCTAssertEqual(WikipediaPreview.parse(mma, matching: "khabib")?.offer.key, "Khabib Nurmagomedov")
        XCTAssertEqual(WikipediaPreview.parse(mma, matching: "mma fighters")?.offer.key, "Khabib Nurmagomedov")

        let ww2 = Data(#"""
        {"pages":[
          {"key":"World_War_II","title":"World War II","description":"Global war from 1939 to 1945"}
        ]}
        """#.utf8)
        XCTAssertEqual(WikipediaPreview.parse(ww2, matching: "world war 2")?.offer.key, "World War II")
        XCTAssertNil(match.thumbnail?.url.query)
        XCTAssertNil(WikipediaPreview.Thumbnail("https://example.com/wikipedia/commons/thumb/7/7a/x.jpg/60px-x.jpg"))
        XCTAssertNil(WikipediaPreview.Thumbnail("//thumb.wikimedia.org/wikipedia/en/thumb/7/7a/x.jpg/60px-x.jpg"))
    }

    func testPreviewOptInIsSeparateAndExcludesPrivateTabsAndShortcuts() {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let prefs = browser.prefs
        let saved = (prefs.wikipediaPreviews, prefs.engineSuggests, prefs.keywords)
        defer {
            (prefs.wikipediaPreviews, prefs.engineSuggests, prefs.keywords) = saved
            browser.closeAll()
        }

        prefs.wikipediaPreviews = false
        prefs.engineSuggests = true
        XCTAssertNil(browser.wikipediaQuestion(for: "compass rose"))

        prefs.wikipediaPreviews = true
        prefs.engineSuggests = false
        prefs.keywords = [Keyword(keyword: "yt", template: "https://www.youtube.com/results?search_query=%s")]
        XCTAssertNotNil(browser.wikipediaQuestion(for: "compass rose"))
        XCTAssertNil(browser.wikipediaQuestion(for: "yt compass rose"))

        browser.newShyTab()
        XCTAssertNil(browser.wikipediaQuestion(for: "compass rose"))
    }
}
