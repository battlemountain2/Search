import AppKit
import XCTest
@testable import Search

@MainActor
final class BangTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testBuiltInListIsCuratedAndAllHTTPS() throws {
        XCTAssertTrue((15...25).contains(Bang.builtIn.count), "curated modest list: \(Bang.builtIn.count)")
        var seenTriggers = Set<String>()
        for bang in Bang.builtIn {
            XCTAssertTrue(seenTriggers.insert(bang.trigger.lowercased()).inserted, "duplicate trigger \(bang.trigger)")
            for alias in bang.aliases {
                XCTAssertTrue(seenTriggers.insert(alias.lowercased()).inserted, "duplicate alias \(alias)")
            }
            let url = try XCTUnwrap(bang.url(for: "swift"), bang.trigger)
            XCTAssertEqual(url.scheme, "https", bang.trigger)
        }
    }

    func testBangParsingAndResolution() throws {
        let cases: [(typed: String, hostSuffix: String, contains: String)] = [
            ("!yt cats", "youtube.com", "search_query=cats"),
            ("  !GH   swift compiler ", "github.com", "q=swift%20compiler"),
            ("!w Alan Turing", "wikipedia.org", "search=Alan%20Turing"),
            ("!g coffee shop", "google.com", "q=coffee%20shop"),
            ("!so swift async", "stackoverflow.com", "q=swift%20async"),
            ("!maps ramen", "google.com", "/maps/search/ramen"),
            ("!amzn mechanical keyboard", "amazon.", "k=mechanical%20keyboard"),
            ("!imdb severance", "imdb.com", "q=severance"),
            ("!r mechanicalkeyboards", "reddit.com", "q=mechanicalkeyboards"),
            ("!x announcements", "x.com", "q=announcements"),
            ("!spotify daft punk", "open.spotify.com", "/search/daft%20punk"),
            ("!mdn fetch api", "developer.mozilla.org", "q=fetch%20api"),
            ("!ddg privacy", "duckduckgo.com", "q=privacy"),
        ]
        for test in cases {
            let matched = try XCTUnwrap(Bang.match(test.typed), test.typed)
            let url = try XCTUnwrap(matched.bang.url(for: test.typed.isEmpty ? "" : matched.query), test.typed)
            XCTAssertTrue(url.host()?.contains(test.hostSuffix) == true, "\(test.typed) -> \(url)")
            XCTAssertTrue(url.absoluteString.contains(test.contains), "\(test.typed) -> \(url)")
        }
    }

    func testURLsAndHashbangsAreNotBroken() {
        for input in [
            "https://example.com/#!/items/1",
            "http://example.com/#!/route?a=1",
            "example.com/#!/dashboard",
            "#!/usr/bin/env",
            "hello !yt cats",
            "!yt",
            "!yt   ",
            "!unknown cats",
            "! hello",
        ] {
            XCTAssertNil(Bang.match(input), input)
        }

        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        defer { browser.closeAll() }
        XCTAssertEqual(browser.destination(for: "https://example.com/#!/items/1")?.absoluteString,
                       "https://example.com/#!/items/1")
        XCTAssertEqual(browser.destination(for: "example.com/#!/route")?.absoluteString,
                       "https://example.com/#!/route")
    }

    func testBangPrecedesKeywordAndKeepsNonBangKeywordsWorking() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let savedKeywords = browser.prefs.keywords
        let savedSuggest = browser.prefs.engineSuggests
        defer {
            browser.prefs.keywords = savedKeywords
            browser.prefs.engineSuggests = savedSuggest
            browser.closeAll()
        }

        // Even if the user has a `yt` keyword pointing elsewhere, `!yt` uses the bang
        // while `yt cats` keeps using the user's keyword shortcut unchanged.
        browser.prefs.keywords = [
            Keyword(keyword: "yt", template: "https://custom-video.example/?q=%s"),
            Keyword(keyword: "!yt", template: "https://custom-bang.example/?q=%s"),
        ]

        let bangURL = try XCTUnwrap(browser.destination(for: "!yt cats"))
        XCTAssertEqual(bangURL.host(), "www.youtube.com")
        XCTAssertTrue(bangURL.absoluteString.contains("cats"))

        let keywordURL = try XCTUnwrap(browser.destination(for: "yt cats"))
        XCTAssertEqual(keywordURL.host(), "custom-video.example")
        XCTAssertTrue(keywordURL.absoluteString.contains("cats"))
    }

    func testEngineSuggestionsAndRichPreviewsDoNotFireForBangInput() {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = (browser.prefs.engineSuggests, browser.prefs.wikipediaPreviews, browser.prefs.engine)
        defer {
            (browser.prefs.engineSuggests, browser.prefs.wikipediaPreviews, browser.prefs.engine) = saved
            browser.siteChip = nil
            browser.closeAll()
        }

        browser.prefs.engine = .google
        browser.prefs.engineSuggests = true
        browser.prefs.wikipediaPreviews = true
        browser.newTab()
        browser.edit()

        XCTAssertNil(browser.engineQuestion(for: "!yt cats"), "bang query must not go to engine")
        XCTAssertNil(browser.engineQuestion(for: "!yt"), "incomplete bang must not go to engine")
        XCTAssertNil(browser.engineQuestion(for: "!unknown cats"), "bang-prefixed input must not go to engine")
        XCTAssertNil(browser.wikipediaQuestion(for: "!w alan turing"), "bang input must not trigger Wikipedia preview")
        XCTAssertNotNil(browser.engineQuestion(for: "cats"), "ordinary words still ask the engine")

        // Inside a Google site chip, `!yt cats` is literal query text.
        browser.siteChip = SearchSite(name: "Google", host: "google.com", template: "https://www.google.com/search?q=%s")
        XCTAssertNotNil(browser.engineQuestion(for: "!yt cats"))
    }

    func testBangPlaceOffersSkipUnrelatedLocalTopHitsAndSiteOffer() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let page = try XCTUnwrap(URL(string: "https://notes.example/gh-swift"))
        browser.history.record(page, title: "!gh swift guide")
        defer {
            browser.history.forget(History.identity(for: page))
            browser.closeAll()
        }

        browser.newTab()
        browser.edit()
        browser.typed = "!gh swift"
        XCTAssertNil(browser.siteOffer)
        XCTAssertNil(browser.ending)
        XCTAssertEqual(browser.offers.first?.kind, .search)
        XCTAssertEqual(browser.offers.first?.title, "GitHub")
        XCTAssertEqual(browser.offers.first?.url.absoluteString, "https://github.com/search?q=swift")
    }

    func testBangPlaceOffersCapCombinedRowsAtThree() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let pastQueries = [
            try XCTUnwrap(URL(string: "https://github.com/search?q=swift%20actor")),
            try XCTUnwrap(URL(string: "https://github.com/search?q=swift%20async")),
            try XCTUnwrap(URL(string: "https://github.com/search?q=swift%20atomics")),
        ]
        for (index, url) in pastQueries.enumerated() {
            browser.history.record(url, title: "GitHub Search \(index)")
        }
        defer {
            for url in pastQueries { browser.history.forget(History.identity(for: url)) }
            browser.closeAll()
        }

        browser.newTab()
        browser.edit()
        let result = browser.placeOffers(for: "!gh swift")
        XCTAssertLessThanOrEqual(result.offers.count, 3)
        XCTAssertEqual(result.offers.count, 3)
        XCTAssertEqual(result.offers.first?.kind, .search)
        XCTAssertEqual(result.offers.dropFirst().map(\.kind), [.searched, .searched])
    }
}
