import AppKit
import XCTest
@testable import Search

@MainActor
final class TopHitPreloadTests: XCTestCase {
    private let fakeToken = "gh" + "p_" + "0000Fake1111Token2222Shape3333Only44"

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    func testPlainBookmarkAndSafeSearchArePreloaded() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = (browser.prefs.returnTakesTop, browser.prefs.engine, browser.prefs.wikipediaPreviews)
        let site = try XCTUnwrap(URL(string: "https://nebula.example/docs"))
        let mark = try XCTUnwrap(browser.bookmarks.add(site, title: "Nebula Docs"))
        defer {
            browser.bookmarks.remove(mark.id)
            (browser.prefs.returnTakesTop, browser.prefs.engine, browser.prefs.wikipediaPreviews) = saved
            browser.closeAll()
        }

        browser.prefs.engine = .google
        browser.prefs.wikipediaPreviews = false
        browser.prefs.returnTakesTop = true
        browser.newTab()
        browser.edit()

        browser.typed = "nebula"
        XCTAssertEqual(browser.preloadedURL, site, "plain bookmark top hit is preloaded when Return goes there")

        browser.typed = "swift concurrency"
        XCTAssertEqual(browser.preloadedURL?.absoluteString,
                       "https://www.google.com/search?q=swift%20concurrency",
                       "safe search destination is preloaded")

        browser.typed = "!yt cats"
        XCTAssertEqual(browser.preloadedURL?.absoluteString,
                       "https://www.youtube.com/results?search_query=cats",
                       "safe !bang search is preloaded")
    }

    func testPrivateTabsNeverPreload() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = browser.prefs.returnTakesTop
        let site = try XCTUnwrap(URL(string: "https://nebula.example/"))
        let mark = try XCTUnwrap(browser.bookmarks.add(site, title: "Nebula"))
        defer {
            browser.bookmarks.remove(mark.id)
            browser.prefs.returnTakesTop = saved
            browser.closeAll()
        }

        browser.prefs.returnTakesTop = true
        browser.newShyTab()
        browser.edit()
        browser.typed = "nebula"
        XCTAssertNil(browser.preloadedURL, "private tab never preloads a bookmark")
        browser.typed = "swift concurrency"
        XCTAssertNil(browser.preloadedURL, "private tab never preloads a search")
    }

    func testSecretBearingURLsAndQueriesAreNeverPreloaded() throws {
        XCTAssertFalse(TopHitPreload.isPlainDestination(try XCTUnwrap(URL(string: "https://example.com/auth?token=abc"))))
        XCTAssertFalse(TopHitPreload.isPlainDestination(try XCTUnwrap(URL(string: "https://example.com/#access_token=abc"))))
        XCTAssertFalse(TopHitPreload.isPlainDestination(try XCTUnwrap(URL(string: "https://user:pass@example.com/"))))
        XCTAssertFalse(TopHitPreload.isPlainDestination(try XCTUnwrap(URL(string: "https://example.com/invite/\(fakeToken)"))))
        XCTAssertFalse(TopHitPreload.isPlainDestination(try XCTUnwrap(URL(string: "file:///etc/passwd"))))
        XCTAssertTrue(TopHitPreload.isPlainDestination(try XCTUnwrap(URL(string: "https://example.com/docs/guide"))))

        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = browser.prefs.returnTakesTop
        let sensitive = try XCTUnwrap(URL(string: "https://app.example/reset?token=secret123"))
        let mark = try XCTUnwrap(browser.bookmarks.add(sensitive, title: "Reset Link"))
        defer {
            browser.bookmarks.remove(mark.id)
            browser.prefs.returnTakesTop = saved
            browser.closeAll()
        }

        browser.prefs.returnTakesTop = true
        browser.newTab()
        browser.edit()

        browser.typed = "reset link"
        XCTAssertNil(browser.preloadedURL, "bookmark with query string is never preloaded")

        browser.typed = fakeToken
        XCTAssertNil(browser.preloadedURL, "secret-shaped query is never preloaded")

        browser.typed = "alice@example.com"
        XCTAssertNil(browser.preloadedURL, "email query is never preloaded")

        browser.typed = "https://brandnew.example/secret-page"
        XCTAssertNil(browser.preloadedURL, "raw unvisited URL is never preloaded")

        browser.typed = "!g \(fakeToken)"
        XCTAssertNil(browser.preloadedURL, "bang query carrying a secret is never preloaded")
    }

    func testPreloadDiscardsOnTextChangeFieldCloseAndPickingAnotherRow() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = (browser.prefs.returnTakesTop, browser.prefs.wikipediaPreviews)
        let site = try XCTUnwrap(URL(string: "https://nebula.example/"))
        let mark = try XCTUnwrap(browser.bookmarks.add(site, title: "Nebula"))
        defer {
            browser.bookmarks.remove(mark.id)
            (browser.prefs.returnTakesTop, browser.prefs.wikipediaPreviews) = saved
            browser.closeAll()
        }

        browser.prefs.returnTakesTop = true
        browser.prefs.wikipediaPreviews = false
        browser.newTab()
        browser.edit()
        browser.typed = "nebula"
        XCTAssertEqual(browser.preloadedURL, site)

        // User picks a different row with arrow key -> discarded.
        browser.walk(1)
        XCTAssertNil(browser.preloadedURL, "picking another row discards preload")

        // Back to automatic top hit, then typed text cleared -> discarded.
        browser.typed = "nebula"
        XCTAssertEqual(browser.preloadedURL, site)
        browser.typed = ""
        XCTAssertNil(browser.preloadedURL, "clearing typed text discards preload")

        // Field closes -> discarded.
        let loaded = try XCTUnwrap(URL(string: "https://example.com/"))
        browser.active?.go(to: loaded)
        browser.edit()
        browser.typed = "nebula"
        XCTAssertEqual(browser.preloadedURL, site)
        browser.dismiss()
        XCTAssertNil(browser.preloadedURL, "closing field discards preload")
    }

    func testOnlyPreloadsDestinationReturnWouldOpen() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = (browser.prefs.returnTakesTop, browser.prefs.engine, browser.prefs.wikipediaPreviews)
        let page = try XCTUnwrap(URL(string: "https://wiki.example/teams/kettlebell-club"))
        browser.history.record(page, title: "Kettlebell Club")
        defer {
            browser.history.forget(History.identity(for: page))
            (browser.prefs.returnTakesTop, browser.prefs.engine, browser.prefs.wikipediaPreviews) = saved
            browser.closeAll()
        }

        browser.prefs.engine = .google
        browser.prefs.wikipediaPreviews = false
        browser.prefs.returnTakesTop = false
        browser.newTab()
        browser.edit()

        // Title match only (no URL completion) with returnTakesTop off:
        // Enter searches "kettlebell", so preload matches the search, not `page`.
        browser.typed = "kettlebell"
        XCTAssertEqual(browser.preloadedURL?.absoluteString, "https://www.google.com/search?q=kettlebell")

        // With returnTakesTop on, Enter opens `page`, so preload targets `page`.
        browser.prefs.returnTakesTop = true
        browser.typed = "kettlebell"
        XCTAssertEqual(browser.preloadedURL, page)
    }
}
