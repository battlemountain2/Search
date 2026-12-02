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
// For the newest tab to make a sound that is out of sight: not the page on
// screen, nor the other page of a pair on screen, nor one out in the
// floating window, which has its own controls. Of this space's row only:
// a tab left playing in another space keeps playing (see Spaces.swift), and
// shows here once you are back in its space, if it is still out of sight.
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
    /// The tab the player is for: the newest to make a sound, of the ones
    /// in this row that are out of sight. Nil with the switch off, with the
    /// tabs across the top, or with the sidebar as icons only or the strip.
    var player: Tab? {
        playerTabs.first
    }

    /// Keep the newest paused tab reachable when other audio takes the player.
    var pausedPlayer: Tab? {
        let candidates = playerTabs
        guard candidates.first?.stilled == false else { return nil }
        return candidates.dropFirst().first(where: \.stilled)
    }

    private var playerTabs: [Tab] {
        guard prefs.showsPlayer, prefs.sidebar, !prefs.iconColumn else { return [] }
        let shown = visibleTabIDs
        return sounding.reversed().compactMap { id in
            guard !shown.contains(id), id != floating else { return nil }
            return tabs.first { $0.id == id }
        }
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
        .contentShape(Rectangle())
        .onTapGesture {
            dismissPreview()
            browser.select(tab)
        }
        .contextMenu {
            Button(showingPreview ? "Hide Media Preview" : "Show Media Preview", systemImage: "play.rectangle") {
                hoverTask?.cancel()
                if showingPreview {
                    dismissPreview()
                } else {
                    keepsPreviewOpen = true
                    previewedPlayer = tab.id
                }
            }
            Button(tab.muted ? "Unmute" : "Mute", systemImage: tab.muted ? "speaker.wave.2" : "speaker.slash") {
                tab.toggleMute()
            }
        }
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
