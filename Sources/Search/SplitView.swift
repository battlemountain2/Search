import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The page area while Split View is on: the AppKit stage that holds the
/// pages (see PaneStage.swift), and over each page what SwiftUI draws there —
/// its cover, its trouble, the field, the find bar — placed from where the
/// stage says the pages are.
struct SplitStage: View {
    @ObservedObject var browser: Browser
    /// Told when the page of a space on its way in is to be drawn
    /// (Browser.aheadDrawn): watched here alone, so nothing else is drawn
    /// again for it.
    @ObservedObject var aheadDrawn: SwipeSide
    /// Each page's corners, as a card (see CardEdge).
    var corner: CGFloat = 0
    /// Their top two square, under the rows above the page inside the card
    /// (Toolbar).
    var squareTop = false
    /// The page lent to WebKit's full screen window, as the window has it:
    /// told with the rest of the chrome, in the same pass (see
    /// ContentView.immersing), never on the stage's own.
    var immersed: Tab.ID? = nil
    @ObservedObject private var drag = TabDrag.shared
    /// Where each page on screen is, as the stage last said.
    @State private var frames: [Tab.ID: CGRect] = [:]
    /// The page under the pointer, with two up.
    @State private var hovered: Tab.ID?
    /// The pointer is on a page's controls (SplitControls.swift): they stay
    /// up even where the stage no longer says it is over that page.
    @State private var onControls: Tab.ID?

    var body: some View {
        // The page of a space on its way in, already (Browser.pageAhead).
        let ahead = browser.pageAhead
        let split = ahead == nil ? browser.activeSplit : nil
        let shown: [Tab] = ahead.map { [$0] }
            ?? split.map { pair in pair.tabs.compactMap { id in browser.tabs.first { $0.id == id } } }
            ?? browser.active.map { [$0] } ?? []
        // The stage alone says how big it is; what is drawn over each page
        // follows the frames it reports and has no say. Laid out beside the
        // stage, a page's frame from a moment ago held the stage at that
        // width: back from a video's full screen, the pages kept the whole
        // window's width, the stage reported it again, and the window's
        // content, too wide, was centred in it — the column cut off at the
        // left and the pages past the right edge, for good.
        PaneStageView(
            tabs: shown, split: split, focused: ahead?.id ?? browser.activeID,
            commit: { id, sizes in browser.setSplitSizes(id, sizes) },
            focus: { tab in browser.focusPane(tab) },
            frames: { frames = $0 },
            action: { action in
                switch action {
                case .swap: browser.swapSplit()
                case .even: browser.evenSplit()
                case .separate: if let tab = browser.active { browser.detachSplit(tab) }
                case .closeBoth: browser.closeSplit()
                case .changeAxis:
                    browser.setSplitAxis(split?.axis == .vertical ? .horizontal : .vertical)
                }
            },
            hover: { hovered = $0 },
            find: browser.finding ? browser : nil,
            accounts: browser.suggesting.map { (browser, $0) },
            pairing: browser.applePairing.map { (browser, $0) },
            corner: corner,
            squareTop: squareTop,
            immersed: immersed,
            transparent: browser.homeBehindChrome
        )
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if shown.isEmpty, ahead == nil,
                   browser.editing && !browser.fieldOnWindow && !browser.editingInline {
                    ZStack {
                        Palette.ground.opacity(0.92)
                        HomeGrid(browser: browser, fitted: true)
                        Omnibox(browser: browser, over: false, fitted: true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(shown) { tab in
                    if let frame = frames[tab.id] {
                        PaneLayers(browser: browser, tab: tab, paired: shown.count > 1, width: frame.width,
                                   hovered: hovered == tab.id, corner: corner, squareTop: squareTop)
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                            // At the pages' own frames, never on a spring:
                            // sprung down to nothing as a tab closed or the
                            // field came up, they overshot below zero, and
                            // AppKit got views of negative size on every
                            // frame before the loop that quit Search (#2139).
                            .transaction { $0.animation = nil }
                    }
                }
                // Move, take out or close the page under the pointer, with
                // Settings › Keyboard & Mouse › Controls over a page in Split
                // View on. Not while a tab is carried over the pages.
                if browser.prefs.splitControls, split != nil, shown.count > 1, drag.preview == nil {
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, tab in
                            if let frame = frames[tab.id], hovered == tab.id || onControls == tab.id {
                                SplitPaneControls(browser: browser, tab: tab, index: index, count: shown.count)
                                    .onHover { on in onControls = on ? tab.id : (onControls == tab.id ? nil : onControls) }
                                    .frame(width: frame.width)
                                    .padding(.top, 8)
                                    .offset(x: frame.minX, y: frame.minY)
                                    .transition(.opacity)
                            }
                        }
                    }
                    .animation(Motion.quick, value: hovered)
                }
                // Over a page it could split, before the hand is at an edge
                // or has stopped: where letting go would split it. Gone once
                // the split itself is shown.
                if drag.preview == nil, let over = drag.over, over.browserID == ObjectIdentifier(browser),
                   let frame = frames[over.targetID] {
                    SplitDropHint(stacked: split?.axis == .vertical)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if let preview = drag.preview, preview.browserID == ObjectIdentifier(browser) {
                    SplitDropPreview(preview: preview,
                                     split: browser.tabs.first { $0.id == preview.targetID }.flatMap(browser.split(for:)))
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(Motion.quick, value: drag.preview)
        .animation(Motion.quick, value: drag.over)
    }
}

/// A page's two sides while a tab is carried over it: the bands that split
/// it, as wide as TabDrag reads them, tinted with the accent colour and
/// outlined so they show on any page, white or dark, and the page shows
/// through. Over the middle, letting go splits nothing; this says so before
/// it happens. They were white at a third, which a white page swallowed.
struct SplitDropHint: View {
    let stacked: Bool

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            edgeIndicator
            Spacer(minLength: 0)
            edgeIndicator
        }
        .padding(stacked ? .vertical : .horizontal, 8)
    }

    private var edgeIndicator: some View {
        Capsule(style: .continuous)
            .fill(Color.accentColor.opacity(0.38))
            .frame(width: stacked ? 72 : 4, height: stacked ? 4 : 72)
    }
}

/// A place a carried tab would go, seen on any page: an accent tint, an
/// accent outline, and a thin dark and light rim around it that one or the
/// other of shows against whatever the page is. `emphasis`: where it will go,
/// not only where it could.
struct SplitDropMark<Label: View>: View {
    let emphasis: Bool
    @ViewBuilder let label: () -> Label

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack {
            shape.fill(Color.accentColor.opacity(emphasis ? 0.22 : 0.14))
            shape.strokeBorder(Color.black.opacity(0.28), lineWidth: emphasis ? 4.5 : 3.5)
            shape.strokeBorder(Color.white.opacity(0.7), lineWidth: emphasis ? 3.5 : 2.5)
            shape.strokeBorder(Color.accentColor.opacity(emphasis ? 1 : 0.85), lineWidth: emphasis ? 2.5 : 1.5)
            label()
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(Palette.ground.opacity(0.85)))
        }
    }
}

/// What is drawn over one page of the stage. Nothing here takes a click
/// meant for the page: where it draws nothing, the page is under the pointer.
private struct PaneLayers: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab
    let paired: Bool
    let width: CGFloat
    var hovered = false
    /// The page's corners, for Search's own pages drawn here (see InternalPages.swift).
    var corner: CGFloat = 0
    var squareTop = false

    private var focused: Bool { browser.activeID == tab.id }

    /// Whose page the other one is, said on the page itself: under the
    /// pointer, or all the time while the tabs are folded away and nothing
    /// else on screen says so.
    @ViewBuilder
    private var whose: some View {
        if paired, !focused, hovered || browser.folded, let host = tab.address?.host(), !tab.isBlank {
            Text(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Palette.ground, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
                .padding(10)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    var body: some View {
        ZStack {
            // The page's own layers — its cover, the floating video's line,
            // its trouble, the history disc — without the page, which is
            // the stage's.
            Page(tab: tab, holdsPage: false, corner: corner, squareTop: squareTop, browser: browser)

            if focused {
                if browser.fieldShowing {
                    CursorGround()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea()
                }
                // The window draws its own field and, on a blank tab, the tiles
                // under it. A second field here could take the keyboard.
                if !browser.blankFieldOnWindow {
                    if tab.isBlank { HomeGrid(browser: browser, fitted: true) }
                    if !browser.fieldOnWindow, !browser.fieldOverPeek, !tab.isBlank || browser.showsBlankField {
                        Omnibox(browser: browser, over: !tab.isBlank, fitted: true, tab: tab.id,
                                corner: corner, squareTop: squareTop)
                    }
                }
            }

            // An empty page of a pair: the field, and the tabs already open,
            // to bring one in. Gone while something is typed, when the field's
            // own list is there.
            if paired, tab.isBlank {
                OpenTabsUntilTyped(typing: browser.typing, browser: browser, blank: tab)
            }

            // What this page asked, over this page alone.
            if let question = browser.paneQuestions.first(where: { $0.tab == tab.id }) {
                PaneQuestionCard(browser: browser, tab: tab, question: question, width: width)
                    .id(question.id)
                    .transition(.opacity)
            }
        }
        // Gone to another page: what the last one asked goes unanswered no
        // longer.
        .onChange(of: tab.committed) { _, _ in browser.dropQuestions(for: tab.id) }
        .animation(Motion.quick, value: browser.paneQuestions.map(\.id))
        .overlay {
            // Over the page the link is on, focused or not.
            if browser.prefs.showsLinks {
                // Beside the downloads tab at the window's edge, not under
                // it (DownloadFlight.swift).
                let room = browser.downloadsEdge ? DownloadFlight.edgeRoom : 0
                let right = browser.prefs.sidebar && browser.prefs.sidePosition == .right
                LinkBubble(status: browser.linkStatus, page: paired ? tab.built : nil,
                           leadingRoom: right ? 0 : room, trailingRoom: right ? room : 0)
            }
        }
        // The accounts under a sign-in box are the stage's (PaneStage.showAccounts):
        // drawn here, they were under the page. So is Apple Passwords' code card
        // (PaneStage.showPairing).
        .overlay(alignment: .topTrailing) { whose }
        .overlay {
            if paired, focused {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.42), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if browser.prefs.edgeDropSplits && browser.prefs.splitView && !tab.isBlank {
                let stacked = browser.split(for: tab)?.axis == .vertical
                let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                layout {
                    EdgeURLDropStrip(stacked: stacked) { url in
                        browser.openLinkBeside(url, from: tab, onLeft: true)
                    }
                    Spacer(minLength: 0)
                    EdgeURLDropStrip(stacked: stacked) { url in
                        browser.openLinkBeside(url, from: tab, onLeft: false)
                    }
                }
            }
        }
        .animation(Motion.quick, value: hovered)
        .background { SplitDropZone(browser: browser, tab: tab, kind: .stage) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tab.label.isEmpty ? "New Tab" : tab.label)
        .accessibilityHint(paired && !focused ? "Click to focus this page" : "")
        .accessibilityAction(named: "Focus page") {
            if paired { browser.focusPane(tab) }
        }
        .clipped()
    }
}

struct SplitDropPreview: View {
    let preview: TabDrag.Preview
    /// The split the page under the hand is in, which the carried tab
    /// joins: its pages are shown with the carried one among them.
    var split: TabSplit? = nil

    /// The order of the panes if the carried tab were dropped here.
    private var dropPosition: (index: Int, paneCount: Int) {
        let panes = (split?.tabs ?? [preview.targetID]).filter { $0 != preview.sourceID }
        let index = panes.firstIndex(of: preview.targetID).map { preview.side == .left ? $0 : $0 + 1 } ?? panes.count
        return (index, panes.count + 1)
    }

    var body: some View {
        let position = dropPosition
        let layout = split?.axis == .vertical ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            ForEach(0..<position.paneCount, id: \.self) { index in
                Group {
                    if index == position.index {
                        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                        shape.fill(Color.accentColor.opacity(0.12))
                            .overlay(shape.strokeBorder(Color.accentColor.opacity(0.72), lineWidth: 1.5))
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Edge drop strip on a page card: dragging any link from a page to the left or
/// right edge opens it directly into side-by-side Split View. Passes normal clicks,
/// hovers, and scrolls straight through to the web view (`hitTest` only engages
/// while a mouse button is held down for a drag).
private struct EdgeURLDropStrip: View {
    let stacked: Bool
    let onDropURL: (URL) -> Void

    @State private var targeted = false

    var body: some View {
        ZStack {
            if targeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.18))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.5)
                    )
                    .padding(8)
                    .overlay {
                        Image(systemName: stacked ? "rectangle.split.1x2" : "rectangle.split.2x1")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            EdgeURLDropNSView(targeted: $targeted, onDropURL: onDropURL)
        }
        .frame(width: stacked ? nil : 14, height: stacked ? 14 : nil)
        .frame(maxWidth: stacked ? .infinity : nil, maxHeight: stacked ? nil : .infinity)
        .animation(Motion.quick, value: targeted)
    }
}

private struct EdgeURLDropNSView: NSViewRepresentable {
    @Binding var targeted: Bool
    let onDropURL: (URL) -> Void

    func makeNSView(context: Context) -> DropReceiver {
        let view = DropReceiver()
        view.registerForDraggedTypes([.URL, .string])
        view.onTargetChange = { isTargeted in
            DispatchQueue.main.async { self.targeted = isTargeted }
        }
        view.onDropURL = onDropURL
        return view
    }

    func updateNSView(_ nsView: DropReceiver, context: Context) {
        nsView.onDropURL = onDropURL
    }

    final class DropReceiver: NSView {
        var onTargetChange: ((Bool) -> Void)?
        var onDropURL: ((URL) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NSEvent.pressedMouseButtons != 0,
                  NSApp.currentEvent?.type == .leftMouseDragged else { return nil }
            return super.hitTest(point)
        }

        private func extractURL(from info: NSDraggingInfo) -> URL? {
            let pb = info.draggingPasteboard
            if let url = NSURL(from: pb) as URL?, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                return url
            }
            if let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let url = URL(string: str), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                return url
            }
            return nil
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard extractURL(from: sender) != nil else { return [] }
            onTargetChange?(true)
            Haptics.tap()
            return .copy
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            onTargetChange?(false)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            onTargetChange?(false)
            guard let url = extractURL(from: sender) else { return false }
            Haptics.click()
            DispatchQueue.main.async { [weak self] in self?.onDropURL?(url) }
            return true
        }
    }
}

/// The tabs already open, on an empty page of a pair, until something is
/// typed: watching the field itself, so the pane isn't drawn again per key.
private struct OpenTabsUntilTyped: View {
    @ObservedObject var typing: FieldState
    let browser: Browser
    let blank: Tab

    var body: some View {
        if typing.typed.isEmpty {
            OpenTabs(browser: browser, blank: blank)
                .transition(.opacity)
        }
    }
}

/// The open tabs an empty page of a pair can take, most recently used
/// first. A click brings one in; the empty page goes.
private struct OpenTabs: View {
    @ObservedObject var browser: Browser
    let blank: Tab

    private var candidates: [Tab] {
        let pair = browser.split(for: blank)
        return browser.tabs
            .filter { tab in
                tab.id != blank.id && pair?.contains(tab.id) != true && !tab.bench
                    && !tab.isBlank && tab.shy == blank.shy
            }
            .sorted { $0.touched > $1.touched }
            .prefix(6)
            .map { $0 }
    }

    /// The Home grid's height and a gap, when this side shows it (HomeGrid,
    /// drawn only on the side you're on).
    private func below(width: CGFloat) -> CGFloat {
        guard browser.activeID == blank.id else { return 0 }
        let grid = browser.prefs.homeTiles ? HomeTiles.height(browser, width: width) : HomeGrid.height(browser, width: width)
        return grid > 0 ? grid + 20 : 0
    }

    var body: some View {
        let list = candidates
        GeometryReader { geo in
            let width = min(Metrics.fieldWidth, max(0, geo.size.width - 28))
            if !list.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Or bring in an open tab")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.muted)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)
                    ForEach(list) { tab in
                        OpenTabRow(tab: tab) { browser.fill(blank, with: tab) }
                    }
                }
                // As wide as the field, its rows' text under the field's.
                .padding(.horizontal, 12)
                .frame(width: width, alignment: .leading)
                .frame(maxWidth: .infinity)
                // Under the field, which stands 60 points above the middle,
                // and under the Home grid when it stands there (#1381).
                .offset(y: geo.size.height / 2 + 10 + below(width: width))
            }
        }
    }
}

private struct OpenTabRow: View {
    @ObservedObject var tab: Tab
    let bring: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Mark(icon: tab.icon, letter: tab.monogram, size: 15)
                .frame(width: 15, height: 15)
            Text(tab.label.isEmpty ? "New Tab" : tab.label)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(hovering ? Palette.ink : Palette.ink.opacity(0.75))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Palette.hover : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: bring)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tab.label)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Bring this tab into the split")
    }
}

/// alert(), confirm() or prompt() from a page of the pair, over that page
/// only: the page dims, the other one goes on working. Named for the site
/// that asks — the asking frame's own — and plain, so nothing on it passes
/// for Search's. It takes no keys by itself: typing meant for the other page
/// stays there, and a prompt's field gets the keys when it is clicked, which
/// also focuses the page. For its first half second it takes no click, so
/// one already on its way can't land on OK.
private struct PaneQuestionCard: View {
    @ObservedObject var browser: Browser
    let tab: Tab
    let question: PaneQuestion
    let width: CGFloat

    @State private var text = ""
    @State private var ready = false

    private var prompting: Bool { if case .prompt = question.kind { return true } else { return false } }

    var body: some View {
        ZStack(alignment: .top) {
            // The page under it, out of reach until it is answered.
            Rectangle()
                .fill(Palette.ground.opacity(0.62))
                .contentShape(Rectangle())
                .onTapGesture { browser.focusPane(tab) }
            VStack(alignment: .leading, spacing: 10) {
                Text(question.host.isEmpty ? "This page says" : question.host)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                ScrollView {
                    Text(question.message)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200)
                .fixedSize(horizontal: false, vertical: true)
                if prompting {
                    TextField("", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13))
                        .onSubmit { if ready { answer(true) } }
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    if question.kind != .alert {
                        choice("Cancel", strong: false) { answer(false) }
                    }
                    choice("OK", strong: true) { answer(true) }
                }
                .padding(.top, 2)
            }
            .padding(18)
            .frame(width: min(380, max(0, width - 32)))
            .background(Palette.ground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.14), radius: 18, y: 6)
            .simultaneousGesture(TapGesture().onEnded { browser.focusPane(tab) })
            .padding(.top, 56)
        }
        .onAppear {
            if case .prompt(let given) = question.kind { text = given }
            let wait = max(0, 0.5 - Date().timeIntervalSince(question.asked))
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { ready = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(question.host.isEmpty ? "This page" : question.host) asks")
    }

    private func answer(_ ok: Bool) {
        browser.answer(question, ok: ok, text: prompting ? text : nil)
    }

    private func choice(_ title: String, strong: Bool, act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(title)
                .font(.system(size: 12.5, weight: strong ? .medium : .regular))
                .foregroundStyle(strong ? Palette.ground : Palette.ink)
                .padding(.horizontal, 14)
                .frame(height: 26)
                .background(strong ? Palette.ink : Palette.ink.opacity(0.07), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!ready)
        .opacity(ready ? 1 : 0.5)
    }
}
