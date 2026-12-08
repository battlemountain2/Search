import AppKit
import WebKit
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

    func testPreloadAdoptionReplacesBlankTabOpensAsideAndDiscardsOnMismatch() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = (browser.prefs.returnTakesTop, browser.prefs.wikipediaPreviews)
        let site = try XCTUnwrap(URL(string: "https://nebula.example/"))
        let other = try XCTUnwrap(URL(string: "https://other.example/"))
        let mark = try XCTUnwrap(browser.bookmarks.add(site, title: "Nebula"))
        defer {
            browser.bookmarks.remove(mark.id)
            (browser.prefs.returnTakesTop, browser.prefs.wikipediaPreviews) = saved
            browser.closeAll()
        }

        browser.prefs.returnTakesTop = true
        browser.prefs.wikipediaPreviews = false
        let blankTab = browser.newTab()
        browser.edit()
        browser.typed = "nebula"

        let preload = Tab(configuration: Web.configuration(space: browser.spaceID))
        _ = preload.web
        browser.testAttachPreload(preload, for: site, typed: "nebula")
        browser.submit()

        XCTAssertTrue(browser.active === preload)
        XCTAssertFalse(browser.tabs.contains { $0.id == blankTab.id })
        XCTAssertNil(blankTab.built)
        XCTAssertNil(browser.preloadedTab)
        XCTAssertNil(browser.preloadedURL)
        XCTAssertFalse(preload.autoMuted)

        // Aside foreground adoption opens a new tab while keeping the existing tab.
        let currentURL = try XCTUnwrap(URL(string: "https://current.example/"))
        let existingTab = browser.open(currentURL, foreground: true)
        browser.edit()
        browser.typed = "nebula"
        let asidePreload = Tab(configuration: Web.configuration(space: browser.spaceID))
        _ = asidePreload.web
        browser.testAttachPreload(asidePreload, for: site, typed: "nebula")
        browser.submit(aside: true, front: true)

        XCTAssertTrue(browser.active === asidePreload)
        XCTAssertTrue(browser.tabs.contains { $0.id == existingTab.id })
        XCTAssertNil(browser.preloadedTab)
        XCTAssertFalse(asidePreload.autoMuted)

        // Stale URL mismatch on submit closes the preloaded tab instead of adopting it.
        browser.edit()
        browser.typed = "nebula"
        let stalePreload = Tab(configuration: Web.configuration(space: browser.spaceID))
        _ = stalePreload.web
        browser.testAttachPreload(stalePreload, for: other, typed: "nebula")
        browser.submit()

        XCTAssertFalse(browser.tabs.contains { $0.id == stalePreload.id })
        XCTAssertNil(stalePreload.built)
        XCTAssertNil(browser.preloadedTab)
    }

    func testPreloadDiscardsOnTabSwitchAndWindowClose() throws {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = (browser.prefs.returnTakesTop, browser.prefs.wikipediaPreviews)
        let site = try XCTUnwrap(URL(string: "https://nebula.example/"))
        let firstURL = try XCTUnwrap(URL(string: "https://first.example/"))
        let secondURL = try XCTUnwrap(URL(string: "https://second.example/"))
        let mark = try XCTUnwrap(browser.bookmarks.add(site, title: "Nebula"))
        defer {
            browser.bookmarks.remove(mark.id)
            (browser.prefs.returnTakesTop, browser.prefs.wikipediaPreviews) = saved
            browser.closeAll()
        }

        browser.prefs.returnTakesTop = true
        browser.prefs.wikipediaPreviews = false
        _ = browser.open(firstURL, foreground: true)
        let secondTab = browser.open(secondURL, foreground: false)
        browser.edit()
        browser.typed = "nebula"

        let switchPreload = Tab(configuration: Web.configuration(space: browser.spaceID))
        _ = switchPreload.web
        browser.testAttachPreload(switchPreload, for: site, typed: "nebula")
        XCTAssertNotNil(switchPreload.built)

        browser.select(secondTab)
        XCTAssertNil(browser.preloadedTab)
        XCTAssertNil(browser.preloadedURL)
        XCTAssertNil(switchPreload.built, "tab switch closes preloaded tab")

        browser.edit()
        browser.typed = "nebula"
        let closePreload = Tab(configuration: Web.configuration(space: browser.spaceID))
        _ = closePreload.web
        browser.testAttachPreload(closePreload, for: site, typed: "nebula")
        XCTAssertNotNil(closePreload.built)

        browser.closeAll()
        XCTAssertNil(browser.preloadedTab)
        XCTAssertNil(browser.preloadedURL)
        XCTAssertNil(closePreload.built, "window close discards and closes preloaded tab")
    }

    func testPreloadDeniesCaptureGrantsPromptsAndJSDialogs() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let browser = Browser(record: WindowRecord())
        browser.forgetCaptureChoices()
        let savedMeetPiP = MeetPiP.on
        let meetURL = try XCTUnwrap(URL(string: "https://meet.google.com/"))
        let meetOrigin = "https://meet.google.com"
        defer {
            MeetPiP.on = savedMeetPiP
            browser.forgetCaptureChoices()
            browser.closeAll()
        }

        MeetPiP.on = true
        browser.newTab()
        let preload = Tab(configuration: Web.configuration(space: browser.spaceID))
        let receiver = PreloadFrameReceiver()
        let controller = preload.web.configuration.userContentController
        controller.add(receiver, name: "preloadFixture")
        defer { controller.removeScriptMessageHandler(forName: "preloadFixture") }
        preload.web.loadHTMLString("<script>webkit.messageHandlers.preloadFixture.postMessage('ready')</script>",
                                   baseURL: meetURL)
        for _ in 0..<200 {
            if receiver.frame != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let frame = try XCTUnwrap(receiver.frame, "WebKit preload fixture did not load")
        browser.testAttachPreload(preload, for: meetURL, typed: "meet")

        // Remembered combined allow must not auto-grant a preloading tab.
        CaptureChoices.set(true, for: .cameraAndMicrophone, origin: meetOrigin)
        var rememberedCapture: WKPermissionDecision?
        browser.askedForCapture(preload.web, origin: frame.securityOrigin, frame: frame,
                                type: .cameraAndMicrophone) { rememberedCapture = $0 }
        XCTAssertEqual(rememberedCapture, .deny)
        XCTAssertNil(browser.asking)

        // Unremembered capture ask must be denied immediately rather than shown over the active tab.
        CaptureChoices.set(nil, for: .cameraAndMicrophone, origin: meetOrigin)
        var promptCapture: WKPermissionDecision?
        browser.askedForCapture(preload.web, origin: frame.securityOrigin, frame: frame,
                                type: .camera) { promptCapture = $0 }
        XCTAssertEqual(promptCapture, .deny)
        XCTAssertNil(browser.asking)

        // queryPermission must never answer .grant for a preloading Meet page.
        CaptureChoices.set(true, for: .camera, origin: meetOrigin)
        var permissionReply: WKPermissionDecision?
        browser.webView(preload.web, queryPermission: "camera", forOrigin: frame.securityOrigin) {
            permissionReply = $0
        }
        XCTAssertEqual(permissionReply, .prompt)

        // JS alert/confirm/prompt must be dismissed without presenting over the active page.
        let dialogsBefore = Dialogs.askedInTest.count
        var alerted = false
        browser.webView(preload.web, runJavaScriptAlertPanelWithMessage: "preload alert", initiatedByFrame: frame) {
            alerted = true
        }
        XCTAssertTrue(alerted)

        var confirmReply: Bool?
        browser.webView(preload.web, runJavaScriptConfirmPanelWithMessage: "preload confirm", initiatedByFrame: frame) {
            confirmReply = $0
        }
        XCTAssertEqual(confirmReply, false)

        var promptReply: String? = "sentinel"
        browser.webView(preload.web, runJavaScriptTextInputPanelWithPrompt: "preload prompt", defaultText: "default",
                        initiatedByFrame: frame) {
            promptReply = $0
        }
        XCTAssertNil(promptReply)
        XCTAssertEqual(Dialogs.askedInTest.count, dialogsBefore)
    }
}

@MainActor
private final class PreloadFrameReceiver: NSObject, WKScriptMessageHandler {
    var frame: WKFrameInfo?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        frame = message.frameInfo
    }
}
