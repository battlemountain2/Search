import SwiftUI
import AppKit

// What plays in another tab, at the foot of the sidebar: the tab's icon
// and title, its pause, and a click on it to go there. Paused from here, it
// stays, with its play and a cross to put it away, until it plays again,
// its page goes or the tab sleeps.
//
// On unless turned off in Settings › Appearance › Tabs, and only with the
// tabs down the side, titles and all: a sidebar of icons alone has no room
// for its title and buttons. Off, nothing of it reaches a page: the pause
// is two lines of script run in Search's world when it is pressed, and
// never before.
//
// A row for each tab making a sound out of sight, the newest at the top:
// not the page on screen, nor the other page of a pair on screen, nor one
// out in the floating window, which has its own controls. A tab left
// playing in another space keeps playing (see Spaces.swift) and has its
// row too; a click on it goes to its space. With profiles in one window,
// so does one playing in another profile's window tucked behind this one.
//
// The pause looks in the page and in each frame below it that played (the
// frames MediaKeys keeps), pauses what plays and remembers it; then WebKit
// suspends whatever a script can't reach — a player in a shadow root, one
// never put in the page, as on most music sites. The play lifts that
// suspension, which resumes only what it held, and plays what was
// remembered. So the row always stays, with its play. Gone to, put away
// with its cross, or its page leaving, the pause is handed to the page: the
// suspended players paused as by their own buttons and the suspension
// lifted, so the page plays as it would and the next page holds nothing.

enum Player {
    static let readyVideo = """
    Array.from(document.querySelectorAll('video')).some(video =>
      video.readyState >= 2 && video.videoWidth > 0 && !video.ended)
    """

    /// What plays here, paused and remembered: the page sees its media
    /// paused, as by its own button, and nothing of who did it. How many.
    static let still = """
    (function () {
      var held = [];
      document.querySelectorAll('audio, video').forEach(function (el) {
        if (el.paused) return;
        held.push(el);
        el.pause();
      });
      window.__officeStilled = held;
      return held.length;
    })()
    """

    /// What `still` paused, playing again: whatever the page played again
    /// itself, or took out of the page, is left as it is.
    static let again = """
    (function () {
      var held = window.__officeStilled || [];
      window.__officeStilled = null;
      held.forEach(function (el) {
        if (!el.paused || !el.isConnected) return;
        var played = el.play();
        if (played && played.catch) played.catch(function () {});
      });
      return held.length;
    })()
    """
}

extension Browser {
    /// The tabs the player is for: every one making a sound out of sight,
    /// pinned or not, in this space or left playing in another, the newest
    /// first. Each has its own row (idea 1332: only the newest showed, so
    /// three of four playing tabs had no row). With profiles in one window,
    /// the tabs playing in the other profiles' windows tucked behind this
    /// one follow (idea 1511: a space of another profile lost the row, and
    /// the music it was for went on with no way back to it). Only which tab
    /// plays, its title and icon: its pages stay in its own profile's
    /// window and store, and a click goes there. Empty with the switch off,
    /// with the tabs across the top, or with the sidebar as icons only.
    var players: [Tab] {
        guard prefs.showsPlayer, prefs.sidebar, !prefs.iconColumn else { return [] }
        let mine = playing(shown: visibleTabIDs)
        guard merges else { return mine }
        // A tucked window has nothing on screen: its tab in front plays out
        // of sight as much as any other.
        return mine + OneWindow.siblings(of: self).filter(\.tucked).flatMap { $0.playing(shown: []) }
    }

    /// This window's own tabs making a sound, the newest first, but those in
    /// `shown` and the one out in the floating window or picture in picture,
    /// which have controls of their own.
    func playing(shown: Set<Tab.ID>) -> [Tab] {
        guard !sounding.isEmpty else { return [] }
        let all = tabs + parkedTabs
        return sounding.reversed().compactMap { id in
            guard !shown.contains(id), id != floating, id != pictured else { return nil }
            guard let tab = all.first(where: { $0.id == id }), !tab.inPictureInPicture else { return nil }
            return tab
        }
    }

    /// The newest of them.
    var player: Tab? { players.first }

    /// A tab from the player, wherever it is: its space comes on screen
    /// first when it was left playing in another, and its profile's window
    /// takes this one's place first when it is another profile's.
    func goToPlayer(_ tab: Tab) {
        if merges, !(tabs + parkedTabs).contains(where: { $0.id == tab.id }),
           let owner = OneWindow.siblings(of: self).first(where: { ($0.tabs + $0.parkedTabs).contains { $0.id == tab.id } }) {
            Browsers.bring(owner, over: self)
            owner.goToPlayer(tab)
            return
        }
        if !tabs.contains(where: { $0.id == tab.id }),
           let space = parked.first(where: { $0.value.tabs.contains { $0.id == tab.id } })?.key {
            switchSpace(to: space)
        }
        guard let tab = tabs.first(where: { $0.id == tab.id }) else { return }
        select(tab)
    }

    /// A tab's sound started or stopped, or the player paused it or let it
    /// go. Started, it is the newest; quiet and not paused from the player,
    /// it has nothing to show.
    func heard(_ tab: Tab, noisy: Bool, stilled: Bool) {
        if noisy {
            guard sounding.last != tab.id else { return }
            sounding.removeAll { $0 == tab.id }
            sounding.append(tab.id)
        } else if !stilled {
            sounding.removeAll { $0 == tab.id }
        } else if prefs.showsPlayer {
            objectWillChange.send()
        }
    }
}

/// The row itself, above the doors at the foot of the sidebar. A card's
/// hairline rather than a tab's ground, so it never reads as one more tab.
struct PlayerRow: View {
    @ObservedObject var browser: Browser
    @ObservedObject var prefs: Preferences
    @ObservedObject var tab: Tab
    let width: CGFloat
    @Binding var previewedPlayer: Tab.ID?
    @Environment(\.greys) private var greys

    @State private var hovering = false
    @State private var keepsPreviewOpen = false
    @State private var hoverTask: DispatchWorkItem?

    private var showingPreview: Bool { previewedPlayer == tab.id }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        VStack(spacing: 0) {
            if showingPreview {
                TabHovercard(browser: browser, tab: tab, isHoveringCard: .constant(false), inlineWidth: width,
                             onDismiss: dismissPreview)
                Divider().padding(.horizontal, 9)
            }
            transportRow
        }
        .frame(width: width)
        .background {
            shape.fill(Palette.ground.opacity(showingPreview ? 0.72 : 0.18))
            shape.fill(Palette.ink.opacity(hovering ? 0.08 : 0.04))
        }
        .overlay { shape.strokeBorder(Palette.hairline, lineWidth: 0.7).allowsHitTesting(false) }
        .contentShape(shape)
        .onHover(perform: hover)
        .onDisappear {
            hoverTask?.cancel()
            dismissPreview()
        }
        .onChange(of: showingPreview) { _, showing in
            if !showing { keepsPreviewOpen = false }
        }
        .animation(Motion.quick, value: hovering)
    }

    private var transportRow: some View {
        HStack(spacing: 7) {
            Mark(icon: tab.icon, letter: tab.monogram, size: prefs.roomyTabs ? 17 : 15)
            Text(tab.label)
                .font(.system(size: prefs.sideTitle, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(hovering ? Palette.ink : Palette.muted)
            Spacer(minLength: 0)
            if tab.stilled && hovering && !showingPreview {
                PlayerButton(symbol: "xmark", help: "Put Away") { tab.handPause() }
            }
            PlayerButton(symbol: tab.stilled ? "play.fill" : "pause.fill", help: tab.stilled ? "Resume playback" : "Pause playback") {
                if tab.stilled { tab.playAgain() } else { tab.still() }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: prefs.sideRow)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hovering ? greys.hover : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Palette.hairline, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        // The buttons take their own clicks; the rest of the row is the way
        // to the tab.
        .onTapGesture { browser.goToPlayer(tab) }
        .onHover { hovering = $0 }
        .help("Go to the tab")
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: tab.stilled)
    }

    private func dismissPreview() {
        hoverTask?.cancel()
        if showingPreview { previewedPlayer = nil }
    }

    private func hover(_ over: Bool) {
        hovering = over
        hoverTask?.cancel()
        guard !keepsPreviewOpen else { return }
        let task = DispatchWorkItem {
            if over && hovering {
                previewedPlayer = tab.id
            } else if !over && !hovering {
                dismissPreview()
            }
        }
        hoverTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + (over ? 0.38 : 0.25), execute: task)
    }
}

/// One of the row's buttons, drawn as the tab's speaker is: a symbol, with
/// the cross's faint disc behind it under the pointer.
private struct PlayerButton: View {
    let symbol: String
    let help: String
    let act: () -> Void

    @State private var hovering = false

    var body: some View {
        MediaControlButton(help, action: act) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(hovering ? Palette.ink : Palette.muted)
                .frame(width: 22, height: 22)
                .background(Palette.ink.opacity(hovering ? 0.11 : 0.045), in: Circle())
                .contentShape(Circle())
        }
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }
}

/// Keep these small controls reachable by keyboard without a lingering
/// system focus ring after a pointer activates one.
struct MediaControlButton<Label: View>: View {
    let title: String
    var allowsFocus = true
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @FocusState private var focused: Bool

    init(_ title: String, allowsFocus: Bool = true, action: @escaping () -> Void,
         @ViewBuilder label: @escaping () -> Label) {
        self.title = title
        self.allowsFocus = allowsFocus
        self.action = action
        self.label = label
    }

    var body: some View {
        Button {
            let event = NSApp.currentEvent?.type
            if event == .leftMouseDown || event == .leftMouseUp { focused = false }
            action()
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .focusable(allowsFocus)
        .focused($focused)
        .focusEffectDisabled(!allowsFocus)
        .help(title)
        .accessibilityLabel(title)
    }
}
