import AppKit
import WebKit
import XCTest
@testable import Search

/// With Dim sleeping tabs on, a pin holding no page looks asleep: one
/// brought back from the last session and only waiting since launch, and
/// one let go of (⌘W, Put to Sleep, asleep in another space) alike. That
/// is the fork's original behavior, restored after the upstream merge made
/// pins waiting since launch look awake instead.
@MainActor
final class PinLooksAwakeTests: XCTestCase {
    private let site = URL(string: "https://pinned.example/")!

    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    private func restored(pinned: Bool) -> Tab {
        _ = NSApplication.shared
        let tab = Tab()
        tab.restore(url: site, title: "Pinned")
        if pinned { tab.pin = "P" }
        return tab
    }

    func testAPinWaitingSinceLaunchLooksAsleep() {
        let tab = restored(pinned: true)
        XCTAssertTrue(tab.asleep, "it holds no page yet")
        XCTAssertTrue(tab.looksAsleep, "waiting since launch still looks asleep")
    }

    func testATabWaitingSinceLaunchStillLooksAsleep() {
        let tab = restored(pinned: false)
        XCTAssertTrue(tab.looksAsleep)
    }

    func testAPinPutDownLooksAsleep() {
        let tab = restored(pinned: true)
        tab.rest()
        XCTAssertTrue(tab.asleep)
        XCTAssertTrue(tab.looksAsleep, "⌘W on a pin puts it down")
    }

    func testAPinPutToSleepLooksAsleep() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let tab = Tab(configuration: configuration)
        tab.setAddressOptimistically(site)
        _ = tab.web
        tab.pin = "P"
        tab.sleep(picture: nil)
        XCTAssertTrue(tab.asleep)
        XCTAssertTrue(tab.looksAsleep)
    }
}
