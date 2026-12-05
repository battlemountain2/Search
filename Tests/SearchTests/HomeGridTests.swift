import AppKit
import SwiftUI
import XCTest
@testable import Search

/// A blank tab shows the Home bookmark chips and a way to add the first one.
@MainActor
final class HomeGridTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func site(_ title: String) -> Bookmark { .site(title, URL(string: "https://\(title.lowercased()).example/")!) }

    func testHomeSitesAreTheTopLevelHomeFoldersPages() {
        _ = NSApplication.shared
        let list = Bookmarks(file: "home-grid-test.json")
        defer { list.retire() }

        list.adopt([site("Elsewhere")])
        XCTAssertEqual(list.homeSites.map(\.title), ["Elsewhere"], "top-level bookmarks are the fallback")

        let many = (0..<20).map { site("S\($0)") }
        list.adopt([.folder("Work", [.folder("Home", [site("Nested")])]),
                    .folder(" home ", [site("A"), .folder("Sub", [site("Deep")]), site("B")] + many)])
        XCTAssertEqual(list.homeSites.prefix(2).map(\.title), ["A", "B"], "any case, top level only, pages only")
        XCTAssertEqual(list.homeSites.count, 16, "four rows of four")

        list.adopt([.folder("Home", [site("A")])])
        XCTAssertEqual(list.homeSites.map(\.label), ["A"], "a change to the list shows at once")
    }

    /// The chips and tiles get a backing of their own over a theme only
    /// (idea 881): a light picture with the Mac in dark mode left their ink
    /// on near white. A chosen picture that can't be read is no theme.
    func testABackingGoesUnderTheTilesOverATheme() throws {
        _ = NSApplication.shared
        let prefs = Shared.prefs
        let was = (prefs.homeTheme, prefs.homeThemeImage)
        defer { (prefs.homeTheme, prefs.homeThemeImage) = was }
        prefs.homeTheme = .off
        XCTAssertFalse(HomeBackground.behind(prefs))
        prefs.homeTheme = .gradient
        XCTAssertTrue(HomeBackground.behind(prefs))
        // A wall, taken out on 27 Nov 2026, is no theme.
        prefs.homeTheme = .mountainLake
        XCTAssertFalse(HomeBackground.behind(prefs))
        prefs.homeTheme = .custom
        prefs.homeThemeImage = "/nowhere/\(UUID().uuidString).png"
        XCTAssertFalse(HomeBackground.behind(prefs))
        let shape = RoundedRectangle(cornerRadius: 14)
        prefs.homeTheme = .solid
        XCTAssertGreaterThan(NSHostingView(rootView: WallBacking(shape: shape).frame(width: 40, height: 20)).fittingSize.width, 0)
    }

    func testGridIsDrawnOnABlankTabOnlyWithSites() {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = browser.bookmarks.roots
        defer { browser.bookmarks.adopt(saved); browser.closeAll() }
        let was = browser.prefs.homeGrid
        defer { browser.prefs.homeGrid = was }
        browser.prefs.homeGrid = true
        func size() -> CGSize { NSHostingView(rootView: HomeGrid(browser: browser)).fittingSize }

        browser.bookmarks.adopt([])
        XCTAssertTrue(HomeGrid.isShowing(for: browser))
        XCTAssertGreaterThan(size().height, 0, "the add button is drawn on its own")
        browser.prefs.homeGrid = false
        XCTAssertEqual(size().height, 0, "the switch also hides the standalone add button")
        browser.prefs.homeGrid = true
        browser.bookmarks.adopt([.folder("Home", [site("A"), site("B")])])
        XCTAssertEqual(browser.active?.isBlank, true)
        XCTAssertGreaterThan(size().height, 0, "drawn for a blank tab")
        browser.prefs.homeGrid = false
        XCTAssertEqual(size().height, 0, "gone with the switch off")
        browser.prefs.homeGrid = true
        browser.active?.restore(url: URL(string: "https://example.com/")!, title: "x")
        XCTAssertEqual(size().height, 0, "gone once the tab has a page")
        XCTAssertEqual(HomeGrid.height(browser), 0, "and what lies under it doesn't make room for it (#1381)")

    }

    /// A Split View's empty side lists the open tabs under the field; with
    /// the grid there too, they go under its tiles rather than over them.
    func testGridHeightIsWhatItDraws() {
        _ = NSApplication.shared
        let browser = Browser(record: WindowRecord())
        let saved = browser.bookmarks.roots
        defer { browser.bookmarks.adopt(saved); browser.closeAll() }
        let was = browser.prefs.homeGrid
        defer { browser.prefs.homeGrid = was }
        browser.prefs.homeGrid = true
        func drawn() -> CGFloat {
            let host = NSHostingView(rootView: HomeGrid(browser: browser).frame(width: 800, height: 800))
            host.frame = NSRect(x: 0, y: 0, width: 800, height: 800)
            host.layoutSubtreeIfNeeded()
            return HomeGrid.height(browser)
        }
        browser.bookmarks.adopt([])
        XCTAssertEqual(drawn(), HomeGrid.chipHeight, "one row for the add button")
        browser.bookmarks.adopt([.folder("Home", (0..<5).map { site("S\($0)") })])
        XCTAssertEqual(drawn(), HomeGrid.chipHeight, "five short labels and the add button fit on one row")
        browser.bookmarks.adopt([.folder("Home", (0..<16).map { site("S\($0)") })])
        XCTAssertGreaterThan(drawn(), HomeGrid.chipHeight, "sixteen chips wrap to more than one row")
        browser.prefs.homeGrid = false
        XCTAssertEqual(drawn(), 0, "nothing with the switch off")

    }

    func testAddHomeSiteAndReorderKeepOrderAndRespectHomeFolder() throws {
        _ = NSApplication.shared
        let list = Bookmarks(file: "home-grid-edit-test.json")
        defer { list.retire() }

        list.adopt([.folder("Home", [site("Alpha"), site("Beta")])])
        XCTAssertEqual(list.homeFolderID, list.roots.first?.id)

        let added = list.addHomeSite(URL(string: "https://youtube.com")!, title: "")
        XCTAssertNotNil(added)
        XCTAssertEqual(list.homeSites.map(\.label), ["Alpha", "Beta", "youtube.com"])
        XCTAssertNil(list.addHomeSite(URL(string: "https://youtube.com")!, title: "Duplicate"))

        let gamma = try XCTUnwrap(added)
        let alpha = try XCTUnwrap(list.homeSites.first)
        list.reorderHomeSite(gamma.id, onto: alpha.id)
        XCTAssertEqual(list.homeSites.map(\.label), ["youtube.com", "Alpha", "Beta"])
        list.reorderHomeSite(gamma.id, onto: list.homeSites[2].id)
        XCTAssertEqual(list.homeSites.map(\.label), ["Alpha", "Beta", "youtube.com"])
    }
}
