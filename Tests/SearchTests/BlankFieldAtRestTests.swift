import AppKit
import XCTest
@testable import Search

/// A blank tab keeps its own field at rest, even with the address line in
/// sight and The field in the middle of the window off: the field is the
/// blank tab's own, as upstream draws it, not only a stand-in while the
/// address line is out of sight. While the line itself is being typed in,
/// that line is the field, so the pane's stays out of the way.
@MainActor
final class BlankFieldAtRestTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    /// A new tab's blank page, with the address line in sight and the
    /// window-centred field off: Brayan's setup at rest.
    private func blank() -> (Browser, () -> Void) {
        _ = NSApplication.shared
        let prefs = Shared.prefs
        let before = (prefs.sidebar, prefs.addressLine, prefs.addressPlace, prefs.sideIcons, prefs.zenTopBar, prefs.fieldOnWindow)
        prefs.zenTopBar = false
        prefs.sidebar = false
        prefs.addressLine = true
        prefs.addressPlace = .side
        prefs.sideIcons = false
        prefs.fieldOnWindow = false
        let browser = Browser(record: WindowRecord())
        browser.welcoming = false
        browser.newsShowing = false
        browser.newTab()
        XCTAssertEqual(browser.active?.isBlank, true)
        XCTAssertFalse(browser.editing, "a new tab's own field, not ⌘L's")
        XCTAssertTrue(browser.addressLineInSight, "the bar is on screen and still the field shows")
        return (browser, {
            browser.closeAll()
            (prefs.sidebar, prefs.addressLine, prefs.addressPlace, prefs.sideIcons, prefs.zenTopBar, prefs.fieldOnWindow) = before
        })
    }

    func testBlankTabKeepsItsFieldAtRestWithAddressLineInSight() {
        let (browser, done) = blank()
        defer { done() }
        XCTAssertTrue(browser.showsBlankField, "the blank tab's field stands at rest")

        // Typing in the line itself: the line is the field, the pane's
        // stays out of the way.
        browser.edit()
        XCTAssertTrue(browser.editingInline, "⌘L types in the bar")
        XCTAssertFalse(browser.showsBlankField, "no second field while the line has the keys")
        browser.dismiss()
        XCTAssertFalse(browser.editing)
        XCTAssertTrue(browser.showsBlankField, "the blank tab's field is back once the line is put away")
    }

    func testLoadedPageAtRestKeepsNoBlankField() {
        let (browser, done) = blank()
        defer { done() }
        browser.active?.go(to: URL(string: "about:blank")!)
        XCTAssertEqual(browser.active?.isBlank, false)
        XCTAssertFalse(browser.editing)
        XCTAssertFalse(browser.showsBlankField, "the change is scoped to blank tabs: a page at rest shows no field")
    }
}
