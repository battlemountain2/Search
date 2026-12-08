import AppKit
import XCTest
@testable import Search

@MainActor
final class SafariSearchRankingTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testTopHitRanksFirstAheadOfSearchAndEngineCompletionsWithSecondaryPlacesAfter() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = (browser.prefs.engineSuggests, browser.prefs.wikipediaPreviews, browser.prefs.engine)
        let primaryBookmark = try XCTUnwrap(URL(string: "https://nebula.example/"))
        let secondaryHistory = try XCTUnwrap(URL(string: "https://nebula.example/docs/getting-started"))
        let mark = try XCTUnwrap(browser.bookmarks.add(primaryBookmark, title: "Nebula"))
        browser.history.record(secondaryHistory, title: "Nebula Docs")
        defer {
            browser.bookmarks.remove(mark.id)
            browser.history.forget(History.identity(for: secondaryHistory))
            (browser.prefs.engineSuggests, browser.prefs.wikipediaPreviews, browser.prefs.engine) = saved
            browser.closeAll()
        }

        browser.prefs.engine = .google
        browser.prefs.engineSuggests = true
        browser.prefs.wikipediaPreviews = false
        browser.newTab()
        browser.edit()
        browser.typed = "nebula"
        browser.mergeEngineSuggestions(["nebula", "nebula pricing", "nebula cli"], words: "nebula")

        let ordered = browser.displayOfferIndices.map { browser.offers[$0] }
        XCTAssertEqual(ordered.first?.url, primaryBookmark, "Top Hit bookmark ranks first")
        XCTAssertEqual(browser.topHitIndex, browser.displayOfferIndices.first)

        // Search + engine completions immediately follow Top Hit, ahead of secondary local places.
        let searchIndex = try XCTUnwrap(ordered.firstIndex { $0.kind == .search })
        let suggestedIndices = ordered.indices.filter { ordered[$0].kind == .suggested }
        let secondaryIndex = try XCTUnwrap(ordered.firstIndex { $0.url == secondaryHistory })
        XCTAssertEqual(searchIndex, 1)
        XCTAssertEqual(suggestedIndices, [2, 3])
        XCTAssertGreaterThan(secondaryIndex, suggestedIndices.last ?? 0,
                             "secondary local places sit below engine completions")
        // "nebula" (same as typed/search) is deduped out of engine suggestions.
        XCTAssertEqual(ordered.filter { $0.kind == .suggested }.map(\.key), ["nebula pricing", "nebula cli"])
    }

    func testTypoTolerantLocalMatchStillRanksAsTopHit() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = (browser.prefs.engineSuggests, browser.prefs.wikipediaPreviews)
        let site = try XCTUnwrap(URL(string: "https://dashboards.example/nodes"))
        let mark = try XCTUnwrap(browser.bookmarks.add(site, title: "Nodes Dashboard"))
        defer {
            browser.bookmarks.remove(mark.id)
            (browser.prefs.engineSuggests, browser.prefs.wikipediaPreviews) = saved
            browser.closeAll()
        }

        browser.prefs.engineSuggests = true
        browser.prefs.wikipediaPreviews = false
        browser.newTab()
        browser.edit()
        // One character typo from "nodes"
        browser.typed = "nodse"
        browser.mergeEngineSuggestions(["nodse meaning", "nodes"], words: "nodse")

        let ordered = browser.displayOfferIndices.map { browser.offers[$0] }
        XCTAssertEqual(ordered.first?.url, site, "typo-tolerant bookmark match ranks as Top Hit")
        XCTAssertEqual(ordered.dropFirst().first?.kind, .search)
    }

    func testDedupeOffersRemovesDuplicateQueriesAndLocalURLsWhileKeepingAnswers() throws {
        let searchURL = try XCTUnwrap(URL(string: "https://www.google.com/search?q=coffee"))
        let suggestSame = try XCTUnwrap(URL(string: "https://www.google.com/search?q=coffee%20shop"))
        let bookmarkURL = try XCTUnwrap(URL(string: "https://coffee.example/"))
        let bookmarkEquivalent = try XCTUnwrap(URL(string: "https://COFFEE.EXAMPLE"))

        let raw = [
            Suggestion(key: "coffee.example", title: "Coffee", url: bookmarkURL, kind: .bookmark),
            Suggestion(key: "coffee.example", title: "Coffee", url: bookmarkEquivalent, kind: .visited),
            Suggestion(key: "4", title: "2 + 2", url: searchURL, kind: .answer),
            Suggestion(key: "coffee", title: "Google", url: searchURL, kind: .search),
            Suggestion(key: "Coffee", title: "Google", url: searchURL, kind: .suggested),
            Suggestion(key: "coffee shop", title: "Google", url: suggestSame, kind: .suggested),
            Suggestion(key: "COFFEE SHOP", title: "Google", url: suggestSame, kind: .suggested),
        ]

        let deduped = Browser.dedupeOffers(raw)
        XCTAssertEqual(deduped.map(\.kind), [.bookmark, .answer, .search, .suggested])
        XCTAssertEqual(deduped.last?.key, "coffee shop")
    }

    func testDedupeOffersPreservesMultipleOpenTabsWithSameURL() throws {
        let sameURL = try XCTUnwrap(URL(string: "https://same.example/docs"))
        let firstID = UUID()
        let secondID = UUID()
        let raw = [
            Suggestion(key: "Docs", title: "same.example/docs", url: sameURL, kind: .open, tab: firstID),
            Suggestion(key: "Docs", title: "same.example/docs", url: sameURL, kind: .open, tab: secondID),
            Suggestion(key: "same.example/docs", title: "Docs", url: sameURL, kind: .bookmark),
            Suggestion(key: "same.example/docs", title: "Docs", url: sameURL, kind: .visited),
        ]

        let deduped = Browser.dedupeOffers(raw)
        XCTAssertEqual(deduped.filter { $0.kind == .open }.compactMap(\.tab), [firstID, secondID])
        XCTAssertEqual(deduped.map(\.kind), [.open, .open, .bookmark])

        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = (browser.prefs.engineSuggests, browser.prefs.wikipediaPreviews)
        defer {
            (browser.prefs.engineSuggests, browser.prefs.wikipediaPreviews) = saved
            browser.closeAll()
        }
        browser.prefs.engineSuggests = false
        browser.prefs.wikipediaPreviews = false
        browser.newTab()
        let firstTab = browser.open(sameURL, foreground: false)
        let secondTab = browser.open(sameURL, foreground: false)

        browser.edit()
        browser.typed = "same"
        let openRows = browser.offers.filter { $0.kind == .open }
        XCTAssertEqual(Set(openRows.compactMap(\.tab)), Set([firstTab.id, secondTab.id]))
    }

    func testExactCommandRemainsAboveTopHitAndSearch() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = (browser.prefs.commandBar, browser.prefs.engineSuggests, browser.prefs.wikipediaPreviews)
        let page = try XCTUnwrap(URL(string: "https://settings.example/"))
        browser.history.record(page, title: "Settings Guide")
        defer {
            browser.history.forget(History.identity(for: page))
            (browser.prefs.commandBar, browser.prefs.engineSuggests, browser.prefs.wikipediaPreviews) = saved
            browser.closeAll()
        }

        browser.prefs.commandBar = true
        browser.prefs.engineSuggests = true
        browser.prefs.wikipediaPreviews = false
        browser.newTab()
        browser.edit()
        browser.typed = "settings"
        browser.mergeEngineSuggestions(["settings app"], words: "settings")

        let ordered = browser.displayOfferIndices.map { browser.offers[$0] }
        XCTAssertTrue(ordered.first?.kind.isCommand == true)
        XCTAssertEqual(ordered.dropFirst().first?.url, page)
    }
}
