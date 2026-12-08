import AppKit
import SwiftUI

/// The bookmarks kept for the New Tab and Empty Space stage, shown as compact
/// editable favicon chips just under the address field so your top sites are
/// a click away without obscuring the canvas or open-tabs list.
struct HomeGrid: View {
    @ObservedObject var browser: Browser
    @ObservedObject private var prefs: Preferences
    @ObservedObject private var typing: FieldState

    static let chipHeight: CGFloat = 30
    static let gap: CGFloat = 6
    static let padding: CGFloat = 10
    static let iconSize: CGFloat = 13
    static let iconGap: CGFloat = 6
    static let labelMaxWidth: CGFloat = 136
    static let fontSize: CGFloat = 12
    static let addChipWidth: CGFloat = 30
    static let emptyAddChipWidth: CGFloat = 56

    @State private var frames: [Bookmark.ID: CGRect] = [:]

    let fitted: Bool
    let high: Bool
    let floating: Bool

    init(browser: Browser, fitted: Bool = false, high: Bool = false, floating: Bool = false) {
        self.browser = browser
        self.fitted = fitted
        self.high = high
        self.floating = floating
        _prefs = ObservedObject(wrappedValue: browser.prefs)
        _typing = ObservedObject(wrappedValue: browser.typing)
    }

    @MainActor
    static func isShowing(for browser: Browser) -> Bool {
        let onBlankOrFloating = browser.active == nil
            || browser.active?.isBlank == true
            || (browser.launching && !browser.summoning)
        guard browser.prefs.homeGrid, !browser.prefs.homeTiles,
              onBlankOrFloating,
              !browser.summoning,
              browser.typing.typed.isEmpty else {
            return false
        }
        return true
    }

    @MainActor
    private static func chipWidth(for site: Bookmark) -> CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        let textWidth = (site.label as NSString).size(withAttributes: [.font: font]).width
        let fit = min(ceil(textWidth) + 1, labelMaxWidth)
        return ceil(padding * 2 + iconSize + iconGap + fit)
    }

    /// How tall the chips stand under the field, nought when not drawn:
    /// `OpenTabsUntilTyped` sits cleanly underneath this height (#1381).
    @MainActor
    static func height(_ browser: Browser, width: CGFloat = Metrics.fieldWidth) -> CGFloat {
        guard isShowing(for: browser) else { return 0 }
        let sites = browser.bookmarks.homeSites
        var widths = sites.map(chipWidth(for:))
        if sites.count < 16 {
            widths.append(sites.isEmpty ? emptyAddChipWidth : addChipWidth)
        }
        var rows = 1
        var used: CGFloat = 0
        for w in widths {
            let need = used == 0 ? w : used + gap + w
            if need > width, used > 0 {
                rows += 1
                used = w
            } else {
                used = need
            }
        }
        return CGFloat(rows) * chipHeight + CGFloat(rows - 1) * gap
    }

    var body: some View {
        if floating {
            chips
        } else if prefs.homeTiles {
            HomeTiles(browser: browser, fitted: fitted, high: high)
        } else if Self.isShowing(for: browser) {
            GeometryReader { page in
                let width = min(Metrics.fieldWidth, max(0, page.size.width - 28))
                let top = Omnibox.floatingFieldTop(in: page.size.height, fitted: fitted, high: high) + 48 + 13
                let room = max(0, page.size.height - top - 16)
                chips
                    .frame(width: width)
                    .frame(maxHeight: room, alignment: .top)
                    .clipped()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, top)
            }
        }
    }

    private var chips: some View {
        let sites = browser.bookmarks.homeSites
        let overLoadedPage = browser.launching && browser.active?.isBlank == false
        return ChipFlow(gap: Self.gap) {
            ForEach(sites) { site in
                Chip(
                    browser: browser,
                    site: site,
                    overPage: overLoadedPage,
                    faviconVersion: typing.faviconVersion
                )
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) {
                    frames[site.id] = $0
                }
                .modifier(BookmarkReorderDrag { point in
                    guard let target = sites.first(where: {
                            $0.id != site.id && frames[$0.id]?.contains(point) == true
                        }) else { return }
                    withAnimation(Motion.quick) {
                        browser.bookmarks.reorderHomeSite(site.id, onto: target.id)
                    }
                })
            }
            if sites.count < 16 {
                AddChip(bookmarks: browser.bookmarks, overPage: overLoadedPage, showsLabel: sites.isEmpty)
            }
        }
        .onAppear { warmFavicons(sites) }
        .onChange(of: sites.map(\.id)) { _, _ in warmFavicons(sites) }
    }

    private func warmFavicons(_ sites: [Bookmark]) {
        guard browser.active?.shy != true else { return }
        for site in sites {
            if let url = site.address { Favicons.shared.fetchSite(for: url) }
        }
    }

    private struct Chip: View {
        @ObservedObject var browser: Browser
        let site: Bookmark
        let overPage: Bool
        var faviconVersion = 0
        @State private var hovering = false
        @State private var editing = false

        var body: some View {
            let _ = faviconVersion
            Button {
                if let url = site.address {
                    browser.openBookmark(url)
                }
            } label: {
                HStack(spacing: HomeGrid.iconGap) {
                    Mark(
                        icon: Favicons.shared.cached(for: site.address),
                        letter: String((site.host ?? site.label).prefix(1)).uppercased(),
                        size: HomeGrid.iconSize
                    )
                    Text(site.label)
                        .font(.system(size: HomeGrid.fontSize, weight: .medium))
                        .foregroundStyle(hovering ? Palette.ink : Palette.ink.opacity(0.82))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: HomeGrid.labelMaxWidth, alignment: .leading)
                }
                .padding(.horizontal, HomeGrid.padding)
                .frame(height: HomeGrid.chipHeight)
                .background(
                    Capsule(style: .continuous)
                        .fill(chipFill)
                )
                .background {
                    if !overPage { WallBacking(shape: Capsule(style: .continuous)) }
                }
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Palette.hairline.opacity(hovering || overPage ? 0.95 : 0.6), lineWidth: 0.75)
                )
                .shadow(color: overPage ? .black.opacity(0.08) : .clear, radius: 6, y: 2)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .overlay {
                if let url = site.address {
                    MiddleClick { browser.pickBookmark(url, inNewTab: true) }
                }
            }
            .contextMenu {
                Button("Edit…", systemImage: "square.and.pencil") { editing = true }
                Divider()
                BookmarkActions(browser: browser, bookmarks: browser.bookmarks, node: site)
            }
            .popover(isPresented: $editing, arrowEdge: .bottom) {
                SiteEditorPopover(
                    titleText: "Edit Bookmark",
                    confirmLabel: "Save",
                    initialAddress: site.url ?? "",
                    initialTitle: site.title,
                    onSave: { url, title in
                        let finalTitle = title.isEmpty ? (url.host().map(Address.withoutWWW) ?? url.absoluteString) : title
                        browser.bookmarks.update(site.id, title: finalTitle, url: url.absoluteString)
                        Favicons.shared.fetchSite(for: url)
                        return nil
                    }
                )
            }
            .onHover { over in
                withAnimation(Motion.quick) { hovering = over }
            }
            .help(site.url ?? site.label)
        }

        private var chipFill: Color {
            if hovering { return overPage ? Palette.ground : Palette.wash }
            return overPage ? Palette.ground.opacity(0.92) : Palette.ink.opacity(0.045)
        }
    }

    private struct AddChip: View {
        let bookmarks: Bookmarks
        let overPage: Bool
        let showsLabel: Bool
        @State private var hovering = false
        @State private var adding = false

        var body: some View {
            Button {
                adding = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                    if showsLabel {
                        Text("Add")
                            .font(.system(size: HomeGrid.fontSize, weight: .medium))
                    }
                }
                .foregroundStyle(hovering || showsLabel ? Palette.ink : Palette.muted)
                .frame(width: showsLabel ? HomeGrid.emptyAddChipWidth : HomeGrid.addChipWidth, height: HomeGrid.chipHeight)
                .background(
                    Capsule(style: .continuous)
                        .fill(hovering ? (overPage ? Palette.ground : Palette.wash) : (overPage ? Palette.ground.opacity(0.75) : Palette.ink.opacity(0.03)))
                )
                .background {
                    if !overPage { WallBacking(shape: Capsule(style: .continuous)) }
                }
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Palette.hairline.opacity(hovering || overPage ? 0.9 : 0.55), lineWidth: 0.75)
                )
                .shadow(color: overPage ? .black.opacity(0.08) : .clear, radius: 6, y: 2)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Add bookmark to Home")
            .accessibilityLabel("Add bookmark to Home")
            .onHover { over in
                withAnimation(Motion.quick) { hovering = over }
            }
            .popover(isPresented: $adding, arrowEdge: .bottom) {
                SiteEditorPopover(
                    titleText: "Add to Home",
                    confirmLabel: "Add",
                    initialAddress: "",
                    initialTitle: "",
                    onSave: { url, title in
                        guard bookmarks.addHomeSite(url, title: title) != nil else {
                            return "Already on Home"
                        }
                        Favicons.shared.fetchSite(for: url)
                        return nil
                    }
                )
            }
        }
    }
}

private struct SiteEditorPopover: View {
    let titleText: String
    let confirmLabel: String
    let onSave: (URL, String) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var title: String
    @State private var error: String?

    init(
        titleText: String,
        confirmLabel: String,
        initialAddress: String,
        initialTitle: String,
        onSave: @escaping (URL, String) -> String?
    ) {
        self.titleText = titleText
        self.confirmLabel = confirmLabel
        self.onSave = onSave
        _address = State(initialValue: initialAddress)
        _title = State(initialValue: initialTitle)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(titleText)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Palette.ink)
            VStack(alignment: .leading, spacing: 6) {
                TextField("Website (e.g. youtube.com)", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
                TextField("Name (optional)", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
            }
            if let error {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel) { submit() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .frame(width: 260)
    }

    private func submit() {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = Address.url(from: trimmedAddress) else {
            error = "Enter a valid web address"
            return
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let message = onSave(url, trimmedTitle) {
            error = message
            return
        }
        dismiss()
    }
}

/// Centred flow layout for compact bookmark chips.
struct ChipFlow: Layout {
    var gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let lines = arrange(subviews, in: width)
        guard !lines.isEmpty else { return .zero }
        let height = lines.reduce(0) { $0 + $1.height } + gap * CGFloat(lines.count - 1)
        return CGSize(width: proposal.width ?? lines.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = arrange(subviews, in: bounds.width)
        var y = bounds.minY
        for line in lines {
            var x = bounds.minX + max(0, (bounds.width - line.width) / 2)
            for item in line.items {
                let yOffset = y + (line.height - item.size.height) / 2
                item.view.place(at: CGPoint(x: x, y: yOffset), proposal: ProposedViewSize(item.size))
                x += item.size.width + gap
            }
            y += line.height + gap
        }
    }

    private struct Line {
        var items: [(view: LayoutSubview, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, in maxWidth: CGFloat) -> [Line] {
        var lines: [Line] = []
        var current = Line()
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            let need = current.items.isEmpty ? size.width : current.width + gap + size.width
            if need > maxWidth, !current.items.isEmpty {
                lines.append(current)
                current = Line()
                current.items = [(view, size)]
                current.width = size.width
                current.height = size.height
            } else {
                current.items.append((view, size))
                current.width = current.items.count == 1 ? size.width : current.width + gap + size.width
                current.height = max(current.height, size.height)
            }
        }
        if !current.items.isEmpty { lines.append(current) }
        return lines
    }
}
