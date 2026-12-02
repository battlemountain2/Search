import AppKit
import XCTest
@testable import Search

/// The switches on for everyone who never touched them (Drice, 25 Nov 2026):
/// on with no line in the settings, off with a line saying off, and the
/// reads outside Preferences agreeing.
@MainActor
final class DefaultsOnTests: XCTestCase {
    override class func setUp() {
        TestWorld.enter()
        super.setUp()
    }

    static let keys = ["privacy.httpsFirst", "tabs.undoReopens", "video.keys", "tabs.popupWindows", "tabs.frontBeside",
                       "tabs.swipeBackCloses", "wheel.smooth", "reader.follows", "pages.capture", "sites.styles",
                       "home.grid", "fold.loadingLine", Motion.lightKey, "float.minimize", "pins.folders", "commandbar",
                       "sidebar.player", "tabs.pinCounts"]
    /// Still off unless turned on.
    static let offKeys = ["search.suggest", "pages.bounce", "passwords.fill.prove", "tabs.lazy", "links.little.tabs"]

    private func read(_ prefs: Preferences) -> [String: Bool] {
        ["privacy.httpsFirst": prefs.triesHTTPSFirst && HTTPSFirst.on,
         "tabs.undoReopens": prefs.undoReopensTab,
         "video.keys": prefs.videoKeys && VideoKeys.on,
         "tabs.popupWindows": prefs.popupWindows,
         "tabs.frontBeside": prefs.frontLinksBeside,
         "tabs.swipeBackCloses": prefs.swipeBackCloses,
         "wheel.smooth": prefs.wheelGlides && WheelGlide.on,
         "reader.follows": prefs.readerFollowsLook,
         "pages.capture": prefs.capturesPages,
         "sites.styles": prefs.sitesStyles && SiteStyles.shared.on,
         "home.grid": prefs.homeGrid,
         "fold.loadingLine": prefs.showsLoadingLine,
         Motion.lightKey: prefs.lightMotion,
         "float.minimize": prefs.floatMinimizes && Float.minimizes,
         "pins.folders": prefs.pinFolders,
         "commandbar": prefs.commandBar,
         "sidebar.player": prefs.showsPlayer,
         "tabs.pinCounts": prefs.showsPinCounts]
    }

    func testOnWithNoLineOffWithALineSayingOff() {
        let store = Store.settings
        let all = Self.keys + Self.offKeys
        let saved = Dictionary(uniqueKeysWithValues: all.map { ($0, store.object(forKey: $0)) })
        let savedLowPower = Motion.testLowPower
        defer {
            for (key, value) in saved {
                if let value { store.set(value, forKey: key) } else { store.removeObject(forKey: key) }
            }
            Motion.testLowPower = savedLowPower
            _ = Preferences()
        }

        all.forEach(store.removeObject(forKey:))
        let fresh = Preferences()
        XCTAssertEqual(read(fresh), Dictionary(uniqueKeysWithValues: Self.keys.map { ($0, true) }))
        XCTAssertFalse(fresh.engineSuggests)
        XCTAssertFalse(fresh.bounces)
        XCTAssertFalse(fresh.asksBeforeFilling)
        XCTAssertFalse(fresh.lazyTabs)
        XCTAssertFalse(fresh.linksFindTabs)
        // Read where they are used, outside Preferences, the same way.
        Motion.testLowPower = true
        XCTAssertTrue(Motion.savingPower, "Save power in Low Power Mode, on")
        store.set("dark", forKey: "reader.look")
        XCTAssertEqual(Reader.look, .dark, "reading mode follows the look chosen")
        store.removeObject(forKey: "reader.look")
        // Nothing is written for a default.
        XCTAssertTrue(Self.keys.allSatisfy { store.object(forKey: $0) == nil })

        Self.keys.forEach { store.set(false, forKey: $0) }
        let off = Preferences()
        XCTAssertEqual(read(off), Dictionary(uniqueKeysWithValues: Self.keys.map { ($0, false) }))
        XCTAssertFalse(Motion.savingPower, "turned off, it stays off")
        XCTAssertEqual(Reader.look, .light, "turned off, the article is light")
    }

    func testInlinePredictionsFollowTheMacUntilChosen() {
        let store = Store.settings
        let saved = store.object(forKey: "inlinePredictions")
        let kept = UserDefaults.standard.object(forKey: Preferences.inlinePredictionsKey)
        defer {
            if let saved { store.set(saved, forKey: "inlinePredictions") } else { store.removeObject(forKey: "inlinePredictions") }
            if let kept { UserDefaults.standard.set(kept, forKey: Preferences.inlinePredictionsKey) }
            else { UserDefaults.standard.removeObject(forKey: Preferences.inlinePredictionsKey) }
        }
        store.removeObject(forKey: "inlinePredictions")
        // An earlier build's false, written with no choice made, goes.
        UserDefaults.standard.set(false, forKey: Preferences.inlinePredictionsKey)
        let fresh = Preferences()
        XCTAssertEqual(fresh.inlinePredictions, Preferences.macPredicts)
        XCTAssertNil(UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[Preferences.inlinePredictionsKey])
        XCTAssertNil(store.object(forKey: "inlinePredictions"))

        store.set(false, forKey: "inlinePredictions")
        let chosen = Preferences()
        XCTAssertFalse(chosen.inlinePredictions)
        XCTAssertEqual(UserDefaults.standard.object(forKey: Preferences.inlinePredictionsKey) as? Bool, false)
    }

    func testWheelGlideSpringIsMonotonicConservesDistanceAndClampsFrameDrops() {
        var spring = WheelGlide.Spring()
        spring.add(CGVector(dx: 0, dy: -WheelGlide.line))
        var deltas: [CGFloat] = []
        var settled = false
        for _ in 0..<120 {
            let result = spring.step(dt: 1.0 / 120)
            deltas.append(result.delta.dy)
            if result.settled {
                settled = true
                break
            }
        }
        XCTAssertTrue(settled, "Single notch settles cleanly")
        XCTAssertEqual(deltas.reduce(0, +), -WheelGlide.line, "Exact pixel distance conserved")
        XCTAssertTrue(deltas.allSatisfy { $0 <= 0 }, "No overshoot or reverse step")
        // Smooth ramp-in: first 120 Hz frame does not spike higher than the peak frame.
        let peak = deltas.map { abs($0) }.max() ?? 0
        XCTAssertLessThan(abs(deltas.first ?? 0), peak, "Spring ramps in smoothly instead of spiking on frame 1")

        // A heavy-page main-thread stall (e.g. 150 ms) is clamped to maxFrame so it cannot jump.
        var stalled = WheelGlide.Spring()
        stalled.add(CGVector(dx: 0, dy: -WheelGlide.line * 3))
        let firstJump = stalled.step(dt: 0.15)
        XCTAssertFalse(firstJump.settled)
        XCTAssertLessThan(abs(firstJump.delta.dy), WheelGlide.line, "Frame-drop clamp prevents huge jumps on stalled frames")

        // Chaining notches mid-glide conserves total distance; reversing direction drops leftover momentum.
        var chained = WheelGlide.Spring()
        chained.add(CGVector(dx: 0, dy: -WheelGlide.line))
        for _ in 0..<6 { _ = chained.step(dt: 1.0 / 120) }
        chained.add(CGVector(dx: 0, dy: -WheelGlide.line))
        var total = chained.done.dy
        for _ in 0..<160 {
            let r = chained.step(dt: 1.0 / 120)
            total += r.delta.dy
            if r.settled { break }
        }
        XCTAssertEqual(total, -WheelGlide.line * 2, "Chained notches conserve full distance")

        var reversed = WheelGlide.Spring()
        reversed.add(CGVector(dx: 0, dy: -WheelGlide.line * 2))
        for _ in 0..<4 { _ = reversed.step(dt: 1.0 / 120) }
        let atTurn = reversed.moved.dy
        reversed.add(CGVector(dx: 0, dy: WheelGlide.line))
        XCTAssertEqual(reversed.velocity.dy, 0, "Reversing scroll direction resets momentum immediately")
        XCTAssertEqual(reversed.target.dy, atTurn + WheelGlide.line, accuracy: 0.001)
    }
}
