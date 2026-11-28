import AppKit
import SwiftUI

/// The bookmarks kept for the New Tab and Empty Space stage — shown as
/// compact favicon chips just under the address field so your top sites are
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

    init(browser: Browser) {
        self.browser = browser
        _prefs = ObservedObject(wrappedValue: browser.prefs)
        _typing = ObservedObject(wrappedValue: browser.typing)
    }

    @MainActor
    static func isShowing(for browser: Browser) -> Bool {
        let onBlankOrFloating = browser.active == nil
            || browser.active?.isBlank == true
            || (browser.launching && !browser.summoning)
        guard browser.prefs.homeGrid,
              onBlankOrFloating,
              !browser.summoning,
              browser.typing.typed.isEmpty,
              !browser.bookmarks.homeSites.isEmpty else {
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
        var rows = 1
        var used: CGFloat = 0
        for site in sites {
            let w = chipWidth(for: site)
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
        if Self.isShowing(for: browser) {
            let sites = browser.bookmarks.homeSites
            let overLoadedPage = browser.launching && browser.active != nil && browser.active?.isBlank == false
            GeometryReader { page in
                let width = min(Metrics.fieldWidth, max(0, page.size.width - 28))
                let top = page.size.height / 2 - 30 + 25 + 12
                let room = max(0, page.size.height - top - 16)
                ChipFlow(gap: Self.gap) {
                    ForEach(sites) { site in
                        Chip(
                            browser: browser,
                            site: site,
                            overPage: overLoadedPage
                        )
                    }
                }
                .frame(width: width)
                .frame(maxHeight: room, alignment: .top)
                .clipped()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, top)
            }
        }
    }

    private struct Chip: View {
        @ObservedObject var browser: Browser
        let site: Bookmark
        let overPage: Bool
        @State private var hovering = false

        var body: some View {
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
            .contextMenu { BookmarkActions(browser: browser, bookmarks: browser.bookmarks, node: site) }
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
}

/// Centred flow layout for compact bookmark chips.
private struct ChipFlow: Layout {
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
