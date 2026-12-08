import SwiftUI
import AppKit
import SecurityInterface

/// A compact, Zen-style floating navigation bar positioned above the web card.
/// Provides visible Back / Forward / Reload controls, an address capsule showing the domain,
/// and an integrated Page Actions & Settings toolbox popover (Zoom, Reader Mode, Split View, Extensions).
struct ZenTopBar: View {
    @ObservedObject var browser: Browser
    @ObservedObject var prefs: Preferences
    var ground = RowGround.own

    static let height: CGFloat = 38

    @State private var capsuleHovered = false
    @State private var showToolbox = false
    @State private var showSiteCard = false
    @State private var capsuleFrame: CGRect = .zero
    @State private var inlineClicks: Any?
    @State private var navWidth: CGFloat = 82
    @State private var extWidth: CGFloat = 76

    private var isIntegrated: Bool {
        ground == .card || (ground == .continuous && prefs.toolbarPlacement == .integrated)
    }

    var body: some View {
        Group {
            if isIntegrated {
                HStack(spacing: 6) {
                    navigationControls
                    integratedAddressBar
                        .frame(maxWidth: .infinity)
                    integratedTrailingCluster
                }
                .padding(.horizontal, ground == .card ? 10 : 10)
            } else {
                ZStack {
                    HStack(spacing: 6) {
                        navigationControls
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { navWidth = $0 }
                        Spacer(minLength: 0)
                        pinnedExtensionsCluster
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { extWidth = $0 }
                    }

                    addressCapsule
                        .padding(.horizontal, max(navWidth, extWidth) + 10)
                }
                .padding(.horizontal, 6)
            }
        }
        .padding(.bottom, isIntegrated ? 0 : 2)
        .frame(height: ZenTopBar.height)
        .modifier(ToolbarContrastModifier(tab: browser.active, enabled: prefs.toolbarMatchesPage))
        .background(WindowDragBar())
        .background {
            if ground != .card {
                ZStack(alignment: .bottom) {
                    if browser.homeBehindChrome {
                        Palette.ground.opacity(HomeBackground.chromeTint)
                    } else {
                        if !browser.glassy, ground != .frame {
                            Palette.ground
                            if !prefs.toolbarMatchesPage { SpaceWash(look: browser.wash) }
                        }
                        if prefs.toolbarMatchesPage {
                            ToolbarTint(tab: browser.active, wash: ground == .frame || browser.glassy ? nil : browser.wash)
                                .clipShape(RoundedRectangle(cornerRadius: ground == .frame ? 8 : 0, style: .continuous))
                        }
                    }
                    if ground == .own, !browser.glassy {
                        Rectangle().fill(Palette.hairline).frame(height: 1)
                    }
                }
            }
        }
        .animation(Motion.glide, value: browser.editingInline)
    }

    // MARK: - Navigation Controls

    @ViewBuilder
    private var navigationControls: some View {
        HStack(spacing: 2) {
            if browser.folded && !prefs.zenTopBarHidesWithFold && prefs.foldButton {
                ZenToolbarButton(
                    icon: prefs.sidePosition == .right ? "sidebar.right" : "sidebar.left",
                    help: "Show Sidebar   ⌘S"
                ) {
                    browser.toggleFold()
                }
            }

            if let tab = browser.active {
                let back = !tab.isBlank && tab.canGoBack
                let forward = !tab.isBlank && tab.canGoForward

                ZenToolbarButton(icon: "chevron.backward", disabled: !back, help: "Back   ⌘[") {
                    browser.back()
                }
                ZenToolbarButton(icon: "chevron.forward", disabled: !forward, help: "Forward   ⌘]") {
                    browser.forward()
                }
                ZenToolbarButton(
                    icon: tab.loading ? "xmark" : "arrow.clockwise",
                    help: tab.loading ? "Stop Loading   esc" : "Reload Page   ⌘R"
                ) {
                    if tab.loading {
                        tab.stop()
                    } else {
                        tab.reload()
                    }
                }
            } else {
                ZenToolbarButton(icon: "chevron.backward", disabled: true, help: "Back   ⌘[") {}
                ZenToolbarButton(icon: "chevron.forward", disabled: true, help: "Forward   ⌘]") {}
                ZenToolbarButton(icon: "arrow.clockwise", disabled: true, help: "Reload Page   ⌘R") {}
            }
        }
    }

    // MARK: - Integrated Address Bar (Dia Style)

    @ViewBuilder
    private var integratedAddressBar: some View {
        let tab = browser.active
        let isEditing = browser.editingInline
        let shy = tab?.shy == true
        let burner = tab?.burner == true
        let highlighted = capsuleHovered || isEditing || showSiteCard || showToolbox

        HStack(spacing: 6) {
            if let tab, (tab.burner || tab.shy || (!tab.isBlank && tab.address?.scheme != "https")) {
                securityButton(for: tab)
            } else if tab == nil || tab?.isBlank == true || isEditing {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.muted.opacity(0.75))
                    .frame(width: 14, height: 14)
            }

            if burner {
                Text("BURNER")
                    .font(.system(size: 8.5, weight: .semibold))
                    .tracking(0.3)
                    .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.30))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.orange.opacity(0.24), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else if shy {
                Text("PRIVATE")
                    .font(.system(size: 8.5, weight: .semibold))
                    .tracking(0.3)
                    .foregroundStyle(Color.purple.opacity(0.95))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.purple.opacity(0.18), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }

            if isEditing {
                AddressField(browser: browser, size: 12.5)
                    .frame(maxWidth: .infinity)
            } else {
                Button {
                    Haptics.tap()
                    if !browser.editing {
                        browser.edit()
                        browser.inlineEdit = true
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let tab, !tab.isBlank {
                            Text(displayDomain(for: tab))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Palette.ink.opacity(0.95))
                                .lineLimit(1)

                            let pageTitle = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
                            let domain = displayDomain(for: tab)
                            if !pageTitle.isEmpty,
                               pageTitle.lowercased() != domain.lowercased(),
                               !pageTitle.lowercased().hasPrefix(domain.lowercased()) {
                                Text("/")
                                    .font(.system(size: 12, weight: .regular))
                                    .foregroundStyle(Palette.muted.opacity(0.45))
                                Text(pageTitle)
                                    .font(.system(size: 12.5, weight: .regular))
                                    .foregroundStyle(Palette.muted.opacity(0.72))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        } else {
                            Text("Search or enter address")
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundStyle(Palette.muted.opacity(0.75))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .focusEffectDisabled()
                .help("Edit the address or search (⌘L)")
            }

            if highlighted, !isEditing, let tab {
                HStack(spacing: 2) {
                    if let pwa = tab.pwa {
                        pwaButton(for: tab, pwa: pwa)
                    }
                    Button {
                        Haptics.tap()
                        showToolbox.toggle()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(showToolbox ? Color.accentColor : Palette.ink.opacity(0.75))
                            .frame(width: 20, height: 20)
                            .background(showToolbox ? Palette.ink.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .focusEffectDisabled()
                    .help("Page Actions & Site Settings")
                    .popover(isPresented: $showToolbox, arrowEdge: .bottom) {
                        UrlToolboxView(browser: browser, tab: tab) {
                            showToolbox = false
                        }
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 27)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    burner ? Color.orange.opacity(highlighted ? 0.18 : 0.11)
                    : (shy ? Color.purple.opacity(highlighted ? 0.18 : 0.11)
                    : (highlighted ? Palette.ink.opacity(0.07) : Color.clear))
                )
        }
        .overlay(alignment: .bottom) {
            if let tab, tab.loading {
                Capsule()
                    .fill(Color.accentColor.opacity(0.8))
                    .frame(height: 1.5)
                    .padding(.horizontal, 6)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(
                    isEditing
                        ? Color.accentColor.opacity(0.50)
                        : (capsuleHovered ? Palette.hairline.opacity(0.75) : Color.clear),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        }
        .animation(Motion.quick, value: capsuleHovered)
        .animation(Motion.quick, value: highlighted)
        .animation(Motion.quick, value: isEditing)
        .overlay(alignment: .topLeading) {
            if isEditing {
                Omnibox(browser: browser, over: false, listOnly: max(min(capsuleFrame.width, 620), 420))
                    .offset(y: 29)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { capsuleFrame = $0 }
        .onChange(of: isEditing, initial: true) { _, on in watchInlineClicks(on) }
        .onDisappear { watchInlineClicks(false) }
        .onHover { capsuleHovered = $0 }
    }

    @ViewBuilder
    private var integratedTrailingCluster: some View {
        ExtensionSlot(browser: browser, edge: .bottom, room: 4, showDoor: false)
    }

    // MARK: - Address Capsule (Clean Office Commun / Zen Style)

    @ViewBuilder
    private var addressCapsule: some View {
        if let tab = browser.active {
            HStack(spacing: 6) {
                if tab.burner || tab.shy || !tab.isBlank {
                    securityButton(for: tab)
                } else {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 15, height: 15)
                        .help("Search or enter an address (⌘L)")
                }

                if tab.burner {
                    Text("BURNER")
                        .font(.system(size: 8.5, weight: .semibold))
                        .tracking(0.3)
                        .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.30))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.orange.opacity(0.24), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else if tab.shy {
                    Text("PRIVATE")
                        .font(.system(size: 8.5, weight: .semibold))
                        .tracking(0.3)
                        .foregroundStyle(Color.purple.opacity(0.95))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.purple.opacity(0.18), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }

                // Domain text / inline address editor
                if browser.editingInline {
                    AddressField(browser: browser, size: 12)
                        .frame(maxWidth: .infinity)
                } else {
                    Button {
                        Haptics.tap()
                        if !browser.editing {
                            browser.edit()
                            browser.inlineEdit = true
                        }
                    } label: {
                        Text(displayDomain(for: tab))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(tab.isBlank ? Palette.muted : Palette.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .focusEffectDisabled()
                    .help("Edit the address or search (⌘L)")
                }

                if let pwa = tab.pwa {
                    pwaButton(for: tab, pwa: pwa)
                }

                // Zen-style Page Actions & Settings button (triggers URL toolbox popover)
                Button {
                    Haptics.tap()
                    showToolbox.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(showToolbox ? Color.accentColor : Palette.muted)
                        .frame(width: 19, height: 19)
                        .background(showToolbox ? Palette.ink.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .focusEffectDisabled()
                .help("Page Actions & Site Settings")
                .popover(isPresented: $showToolbox, arrowEdge: .bottom) {
                    UrlToolboxView(browser: browser, tab: tab) {
                        showToolbox = false
                    }
                }
            }
            .padding(.leading, 7)
            .padding(.trailing, 3)
            .frame(minWidth: 180, maxWidth: browser.editingInline ? 520 : (isIntegrated ? 440 : 380), maxHeight: 24)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(capsuleFill(for: tab))
            )
            .overlay(alignment: .bottom) {
                if tab.loading {
                    Capsule()
                        .fill(Color.accentColor.opacity(0.75))
                        .frame(height: 1.5)
                        .padding(.horizontal, 8)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(capsuleStroke(for: tab), lineWidth: 0.5)
            )
            .overlay {
                if !tab.shy && !tab.burner && !browser.editingInline {
                    let active = capsuleHovered || showToolbox || showSiteCard
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            Palette.hairline.opacity(active ? 0.95 : (isIntegrated ? 0 : 0.65)),
                            lineWidth: 0.5
                        )
                        .allowsHitTesting(false)
                }
            }
            .animation(Motion.quick, value: capsuleHovered)
            .animation(Motion.quick, value: showToolbox)
            .animation(Motion.quick, value: tab.loading)
            .overlay(alignment: .topLeading) {
                if browser.editingInline {
                    Omnibox(browser: browser, over: false, listOnly: max(capsuleFrame.width, 360))
                        .offset(y: 28)
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { capsuleFrame = $0 }
            .onChange(of: browser.editingInline, initial: true) { _, on in watchInlineClicks(on) }
            .onDisappear { watchInlineClicks(false) }
            .onHover { capsuleHovered = $0 }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 15, height: 15)

                if browser.editingInline {
                    AddressField(browser: browser, size: 12)
                        .frame(maxWidth: .infinity)
                } else {
                    Button {
                        Haptics.tap()
                        if !browser.editing {
                            browser.edit()
                            browser.inlineEdit = true
                        }
                    } label: {
                        Text("Search or enter address")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .focusEffectDisabled()
                    .help("Search or enter an address (⌘L)")
                }
            }
            .padding(.leading, 7)
            .padding(.trailing, 3)
            .frame(minWidth: 180, maxWidth: browser.editingInline ? 520 : (isIntegrated ? 440 : 380), maxHeight: 24)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        (capsuleHovered || browser.editingInline)
                            ? Palette.ink.opacity(0.085)
                            : (isIntegrated ? Color.clear : Palette.ink.opacity(0.045))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        browser.editingInline
                            ? Color.accentColor.opacity(0.45)
                            : Palette.hairline.opacity(capsuleHovered ? 0.95 : (isIntegrated ? 0 : 0.65)),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            )
            .animation(Motion.quick, value: capsuleHovered)
            .overlay(alignment: .topLeading) {
                if browser.editingInline {
                    Omnibox(browser: browser, over: false, listOnly: max(capsuleFrame.width, 360))
                        .offset(y: 28)
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { capsuleFrame = $0 }
            .onChange(of: browser.editingInline, initial: true) { _, on in watchInlineClicks(on) }
            .onDisappear { watchInlineClicks(false) }
            .onHover { capsuleHovered = $0 }
        }
    }

    private func displayDomain(for tab: Tab) -> String {
        if let host = tab.address?.host, !host.isEmpty {
            return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        }
        return tab.title.isEmpty ? "Search or enter address" : tab.title
    }

    private func capsuleFill(for tab: Tab) -> Color {
        if tab.burner { return Color.orange.opacity(0.12) }
        if tab.shy { return Color.purple.opacity(0.12) }
        if capsuleHovered || showToolbox || showSiteCard || browser.editingInline {
            return Palette.ink.opacity(0.085)
        }
        return isIntegrated ? .clear : Palette.ink.opacity(0.045)
    }

    private func capsuleStroke(for tab: Tab) -> Color {
        if browser.editingInline { return Color.accentColor.opacity(0.45) }
        if tab.burner { return Color(red: 1.0, green: 0.62, blue: 0.16).opacity(0.36) }
        if tab.shy { return Color(red: 0.78, green: 0.65, blue: 1.0).opacity(0.32) }
        return .clear
    }

    private func watchInlineClicks(_ on: Bool) {
        if let inlineClicks { NSEvent.removeMonitor(inlineClicks) }
        inlineClicks = nil
        guard on else { return }
        inlineClicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated {
                guard browser.editingInline, let view = event.window?.contentView else { return }
                let at = event.locationInWindow
                let point = CGPoint(x: at.x, y: view.bounds.height - at.y)
                let below = browser.offers.isEmpty ? 0 : CGFloat(browser.offers.count) * 44 + 20
                let w = max(capsuleFrame.width, isIntegrated ? 420 : 360)
                let room = CGRect(x: capsuleFrame.minX, y: capsuleFrame.minY, width: w, height: capsuleFrame.height + below)
                guard !room.contains(point) else { return }
                browser.dismiss()
            }
            return event
        }
    }

    @ViewBuilder
    private func securityButton(for tab: Tab) -> some View {
        Button {
            Haptics.tap()
            showSiteCard.toggle()
        } label: {
            if tab.burner {
                Image(systemName: "flame.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.16))
                    .frame(width: 15, height: 15)
                    .background(showSiteCard ? Color.orange.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 3.5))
            } else if tab.shy {
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.82, green: 0.70, blue: 1.0))
                    .frame(width: 15, height: 15)
                    .background(showSiteCard ? Color.purple.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 3.5))
            } else {
                Image(systemName: tab.address?.scheme == "https" ? "lock.fill" : "globe")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(tab.address?.scheme == "https" ? Palette.safe : Palette.muted)
                    .frame(width: 15, height: 15)
                    .background(showSiteCard ? Palette.ink.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 3.5))
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .help(tab.burner ? "Burner Tab: isolated session inside this Space; wiped when closed"
              : (tab.shy ? "Private Browsing Session: no history, cookies, or cache are saved"
                 : "View site security, certificate & permissions"))
        .popover(isPresented: $showSiteCard, arrowEdge: .bottom) {
            SiteSecurityPopoverView(browser: browser, tab: tab) {
                showSiteCard = false
            }
        }
    }

    @ViewBuilder
    private func pwaButton(for tab: Tab, pwa: PWAInfo) -> some View {
        let isInstalled = PWAInstaller.isInstalled(for: tab)
        Button {
            Haptics.tap()
            if isInstalled {
                PWAInstaller.launch(for: tab)
            } else {
                PWAInstaller.install(for: tab, browser: browser)
            }
        } label: {
            Image(systemName: isInstalled ? "arrow.up.forward.app.fill" : "arrow.down.app")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(isInstalled ? Palette.ink.opacity(0.8) : Palette.muted)
                .frame(width: 17, height: 17)
                .background(Palette.ink.opacity(isInstalled ? 0.08 : 0.05), in: RoundedRectangle(cornerRadius: 3.5))
                .overlay(
                    RoundedRectangle(cornerRadius: 3.5)
                        .strokeBorder(isInstalled ? Palette.hairline.opacity(0.75) : Color.clear, lineWidth: 0.5)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .help(isInstalled ? "Open in \(pwa.name) (Desktop App)" : "Install \(pwa.name) as Desktop App")
    }

    // MARK: - Pinned Extensions Cluster (Top Right)

    @ViewBuilder
    private var pinnedExtensionsCluster: some View {
        HStack(spacing: 2) {
            ExtensionSlot(browser: browser, edge: .bottom, room: 4, showDoor: false)
        }
        .frame(minWidth: 80, alignment: .trailing)
    }
}

// MARK: - Zen URL Toolbox Popover (Column / Zen Style)

struct UrlToolboxView: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab
    let onDismiss: () -> Void

    @State private var copiedLink = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. Quick Actions Row
            HStack(spacing: 4) {
                ToolboxPillButton(
                    icon: copiedLink ? "checkmark" : "square.and.arrow.up",
                    label: copiedLink ? "Copied" : "Share",
                    iconColor: copiedLink ? Palette.safe : nil
                ) {
                    if let url = tab.address {
                        CleanLink.copy(url)
                        copiedLink = true
                        Haptics.tap()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedLink = false }
                    }
                }

                ToolboxPillButton(icon: "camera", label: "Capture") {
                    Haptics.click()
                    browser.toggleSnap()
                    onDismiss()
                }

                ToolboxPillButton(
                    icon: browser.veiling ? "eye.slash.fill" : "eye.slash",
                    label: "Hide",
                    isActive: browser.veiling
                ) {
                    Haptics.tap()
                    onDismiss()
                    DispatchQueue.main.async { browser.toggleHiding() }
                }

                let bookmarked = tab.address.map { browser.bookmarks.contains($0) } ?? false
                ToolboxPillButton(
                    icon: bookmarked ? "bookmark.fill" : "bookmark",
                    label: bookmarked ? "Saved" : "Save",
                    isActive: bookmarked
                ) {
                    Haptics.tap()
                    browser.bookmarks.toggle(tab)
                }
            }
            .padding(.horizontal, MenuMetrics.text - MenuMetrics.inset)
            .padding(.top, 6)
            .padding(.bottom, 6)

            if #available(macOS 15.4, *) {
                ToolboxExtensions(browser: browser, extensions: .shared, onDismiss: onDismiss)
            }

            PopoverSeparator()

            // 3. Page Controls (Office Commun MenuMetrics rows)
            PopoverZoomRow(browser: browser, tab: tab)

            PopoverMenuRow(
                title: tab.reader ? "Exit Reader View" : "Reader View",
                trailing: tab.reader ? "On" : nil
            ) {
                Haptics.tap()
                browser.toggleReader()
                onDismiss()
            }

            if browser.prefs.splitView, !tab.bench {
                let closingSplit = browser.activeSplit != nil && browser.pickedSplit == nil
                PopoverMenuRow(title: closingSplit ? "Close Split View" : "Split Current Page") {
                    Haptics.click()
                    browser.splitKey()
                    onDismiss()
                }
            }

            let isInstalled = PWAInstaller.isInstalled(for: tab)
            let pwaName = tab.pwa?.name ?? "Desktop App"
            PopoverMenuRow(
                title: isInstalled ? "Open in \(pwaName)" : "Install as Desktop App…",
                trailing: isInstalled ? "App" : nil
            ) {
                Haptics.tap()
                if isInstalled {
                    PWAInstaller.launch(for: tab)
                } else {
                    PWAInstaller.install(for: tab, browser: browser)
                }
                onDismiss()
            }

            if isInstalled {
                PopoverMenuRow(title: "Reinstall Desktop App…") {
                    Haptics.tap()
                    PWAInstaller.install(for: tab, browser: browser)
                    onDismiss()
                }
            }

            if !PWAInstaller.installedApps().isEmpty {
                PopoverMenuRow(title: "Refresh All Installed Apps") {
                    Haptics.tap()
                    let count = PWAInstaller.refreshInstalledApps()
                    browser.announce(count > 0 ? "Refreshed \(count) web app\(count == 1 ? "" : "s")" : "No installed web apps found")
                    onDismiss()
                }
            }

            PopoverSeparator()

            PopoverMenuRow(
                title: copiedLink ? "Copied Address" : "Copy Clean Address",
                trailing: "⌘L"
            ) {
                Haptics.tap()
                if let url = tab.address {
                    CleanLink.copy(url)
                } else {
                    browser.copyAddress()
                }
                copiedLink = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedLink = false }
            }
        }
        .padding(.vertical, MenuMetrics.pad)
        .frame(width: 268)
        .popoverGround()
    }
}

@available(macOS 15.4, *)
private struct ToolboxExtensions: View {
    let browser: Browser
    @ObservedObject var extensions: Extensions
    let onDismiss: () -> Void

    var body: some View {
        if !extensions.installed.isEmpty {
            PopoverSeparator()
            PopoverSectionHeader(title: "Extensions")

            let actions = Dictionary(uniqueKeysWithValues: extensions.buttons.map { ($0.id, $0) })
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(extensions.installed) { item in
                        tile(for: item, action: actions[item.id])
                    }
                    Button {
                        Haptics.tap()
                        browser.lead(to: InternalPage(.settings, "extensions"))
                        onDismiss()
                    } label: {
                        itemLabel("Manage", muted: true) {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        }
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .focusEffectDisabled()
                }
                .padding(.horizontal, MenuMetrics.text)
            }
            .padding(.vertical, 4)
        }
    }

    private func tile(for item: Installed, action: Extensions.Button?) -> some View {
        let icon = action ?? Extensions.Button(
            id: item.id, name: item.name, label: item.name,
            icon: extensions.contexts[item.id]?.webExtension.icon(for: CGSize(width: 16, height: 16)),
            badge: "", enabled: item.enabled, pinned: item.pinned ?? false
        )
        let label = itemLabel(item.name, muted: !item.enabled) {
            ExtensionIcon(button: icon, size: 16)
        }
        return Group {
            if item.enabled, action != nil {
                Button {
                    Haptics.tap()
                    extensions.press(item.id, in: browser)
                    onDismiss()
                } label: { label }
                .buttonStyle(.plain)
                .focusable(false)
                .focusEffectDisabled()
            } else {
                label
            }
        }
        .contentShape(Rectangle())
        .help(item.enabled ? icon.label : "\(item.name) (Disabled)")
        .contextMenu {
            ExtensionActions(id: item.id, name: item.name, browser: browser, extensions: extensions,
                             showsEnableSwitch: true, onOpenOptions: onDismiss)
        }
    }

    private func itemLabel<Icon: View>(_ title: String, muted: Bool, @ViewBuilder icon: () -> Icon) -> some View {
        VStack(spacing: 3) {
            icon()
                .frame(width: 30, height: 30)
                .background(Palette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(Color(nsColor: muted ? .secondaryLabelColor : .labelColor))
                .lineLimit(1)
                .frame(width: 46)
        }
    }
}

private struct ZenToolbarButton: View {
    let icon: String
    var disabled = false
    let help: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(disabled ? Palette.muted.opacity(0.35) : Palette.ink)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(!disabled && hovering ? Palette.ink.opacity(0.08) : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .disabled(disabled)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .help(help)
    }
}

private struct ToolboxPillButton: View {
    let icon: String
    let label: String
    var iconColor: Color? = nil
    var isActive: Bool = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(iconColor ?? (isActive ? Color(nsColor: .labelColor) : Color(nsColor: .labelColor).opacity(0.85)))
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(
                RoundedRectangle(cornerRadius: MenuMetrics.highlight, style: .continuous)
                    .fill(hovered ? Palette.ink.opacity(0.08) : (isActive ? Palette.ink.opacity(0.06) : Palette.ink.opacity(0.03)))
            )
            .animation(Motion.quick, value: hovered)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { hovered = $0 }
    }
}

private struct PopoverSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .lineLimit(1)
            .padding(.leading, MenuMetrics.text)
            .padding(.trailing, MenuMetrics.trailing)
            .frame(height: 20, alignment: .leading)
    }
}

private struct PopoverSeparator: View {
    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(height: 1)
            .padding(.horizontal, MenuMetrics.rule)
            .frame(height: MenuMetrics.separator)
    }
}

private struct PopoverMenuRow: View {
    let title: String
    var trailing: String? = nil
    var destructive: Bool = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
                .font(MenuMetrics.font)
                .foregroundStyle(hovering ? Color.white : (destructive ? Palette.unsafe : Color(nsColor: .labelColor)))
                .lineLimit(1)
            Spacer(minLength: 16)
            if let trailing {
                Text(trailing)
                    .font(MenuMetrics.font)
                    .foregroundStyle(hovering ? Color.white : Color(nsColor: .secondaryLabelColor))
                    .lineLimit(1)
            }
        }
        .padding(.leading, MenuMetrics.text - MenuMetrics.inset)
        .padding(.trailing, MenuMetrics.trailing - MenuMetrics.inset)
        .frame(height: MenuMetrics.row)
        .background(
            RoundedRectangle(cornerRadius: MenuMetrics.highlight, style: .continuous)
                .fill(hovering ? MenuMetrics.selection : .clear)
        )
        .padding(.horizontal, MenuMetrics.inset)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
    }
}

private struct PopoverZoomRow: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab

    var body: some View {
        HStack(spacing: 0) {
            Text("Zoom")
                .font(MenuMetrics.font)
                .foregroundStyle(Color(nsColor: .labelColor))
            Spacer(minLength: 20)
            ZoomStepButton(symbol: "minus", help: "Zoom Out") {
                let snapped = ((tab.zoom * 10).rounded() / 10) - 0.1
                tab.magnify(to: max(0.4, snapped))
            }
            Button {
                Haptics.tap()
                browser.resetZoom()
            } label: {
                Text("\(Int((tab.zoom * 100).rounded()))%")
                    .font(MenuMetrics.font)
                    .monospacedDigit()
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .frame(width: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .focusEffectDisabled()
            .help("Actual Size")
            ZoomStepButton(symbol: "plus", help: "Zoom In") {
                let snapped = ((tab.zoom * 10).rounded() / 10) + 0.1
                tab.magnify(to: min(3.0, snapped))
            }
        }
        .padding(.leading, MenuMetrics.text)
        .padding(.trailing, MenuMetrics.inset + 4)
        .frame(height: MenuMetrics.row)
    }
}

private struct ZoomStepButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hovering ? Color.white : Color(nsColor: .labelColor))
                .frame(width: 22, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hovering ? MenuMetrics.selection : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .help(help)
    }
}

// MARK: - Native macOS Window Drag & Double-Click Zoom

struct WindowDragBar: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragNSView {
        WindowDragNSView()
    }
    func updateNSView(_ nsView: WindowDragNSView, context: Context) {}
}

final class WindowDragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            window?.performZoom(nil)
        } else {
            window?.performDrag(with: event)
        }
    }
}

// MARK: - Site Security & Permissions Popover (Office Commun Menu Style)

struct SiteSecurityPopoverView: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab
    let close: () -> Void

    @State private var copiedAddress = false

    private var hostTitle: String {
        if let host = tab.address?.host(), !host.isEmpty { return host }
        return tab.title.isEmpty ? "This Page" : tab.title
    }

    private var isSecure: Bool {
        tab.address?.scheme == "https"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PopoverSectionHeader(title: hostTitle)

            // Connection Status
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: tab.shy ? "eye.slash" : (isSecure ? "lock" : "lock.open"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tab.shy ? Color.purple : (isSecure ? Palette.safe : Palette.unsafe))
                    .frame(width: 14, alignment: .center)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.shy ? "Private tab" : (isSecure ? "Connection is secure" : "Connection is not secure"))
                        .font(MenuMetrics.font)
                        .foregroundStyle(Color(nsColor: .labelColor))
                    Text(tab.shy
                         ? "History, cookies, and site data aren't saved once closed."
                         : (isSecure
                            ? "Your passwords and messages are private when sent to this site."
                            : "Don't enter passwords or sensitive info on this site."))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, MenuMetrics.text)
            .padding(.trailing, MenuMetrics.trailing)
            .padding(.vertical, 6)

            if let trust = tab.built?.serverTrust {
                PopoverMenuRow(title: "Certificate Details…") {
                    close()
                    DispatchQueue.main.async {
                        if let window = Links.window {
                            SFCertificatePanel.shared().beginSheet(
                                for: window, modalDelegate: nil, didEnd: nil, contextInfo: nil, trust: trust, showGroup: false
                            )
                        }
                    }
                }
            }

            PopoverSeparator()

            if let url = tab.pageAddress, let host = browser.curtain.host(of: url) {
                HStack {
                    Text("Block Ads & Trackers")
                        .font(MenuMetrics.font)
                        .foregroundStyle(Color(nsColor: .labelColor))
                    Spacer(minLength: 20)
                    Switch(on: Binding(
                        get: { !Shield.shared.isPaused(on: host) },
                        set: { on in
                            Shield.shared.pause(host, !on)
                            tab.reload()
                        }
                    ))
                }
                .padding(.leading, MenuMetrics.text)
                .padding(.trailing, MenuMetrics.trailing)
                .frame(height: MenuMetrics.row)
            }

            if browser.canDusk(tab) {
                HStack {
                    Text("Darken This Site")
                        .font(MenuMetrics.font)
                        .foregroundStyle(Color(nsColor: .labelColor))
                    Spacer(minLength: 20)
                    Switch(on: Binding(
                        get: { tab.dusked },
                        set: { on in
                            browser.dusk(on, tab)
                            if !on {
                                tab.built?.evaluateInSearch("if (window.__officeDusk) { window.__officeDusk.force(false); window.__officeDusk.update({on:false}); }")
                            }
                        }
                    ))
                }
                .padding(.leading, MenuMetrics.text)
                .padding(.trailing, MenuMetrics.trailing)
                .frame(height: MenuMetrics.row)
            }

            if tab.pageAddress?.host() != nil {
                HStack {
                    Text("Chrome Mask")
                        .font(MenuMetrics.font)
                        .foregroundStyle(Color(nsColor: .labelColor))
                    Spacer(minLength: 20)
                    Switch(on: Binding(
                        get: { ChromeMask.shared.isMasked(url: tab.pageAddress) },
                        set: { _ in
                            let nowMasked = ChromeMask.shared.toggle(for: tab.pageAddress)
                            tab.built?.customUserAgent = nowMasked ? ChromeMask.chromeUserAgent : nil
                            tab.reload(fromOrigin: true)
                        }
                    ))
                }
                .padding(.leading, MenuMetrics.text)
                .padding(.trailing, MenuMetrics.trailing)
                .frame(height: MenuMetrics.row)
            }

            if let url = tab.pageAddress, let scheme = url.scheme, let host = url.host() {
                let origin = Browser.origin(scheme, host, url.port ?? 0)
                PopoverSeparator()
                PopoverSectionHeader(title: "Permissions")
                permissionRow(title: "Camera", kind: .camera, origin: origin)
                permissionRow(title: "Microphone", kind: .microphone, origin: origin)
                permissionRow(title: "Location", kind: .location, origin: origin)
                permissionRow(title: "Notifications", kind: .notifications, origin: origin)
            }

            PopoverSeparator()

            PopoverMenuRow(title: copiedAddress ? "Copied Address" : "Copy Clean Address") {
                Haptics.tap()
                if let url = tab.address {
                    CleanLink.copy(url)
                    copiedAddress = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedAddress = false }
                }
            }

            if tab.pageAddress?.host()?.isEmpty == false {
                PopoverMenuRow(title: "Clear Cookies & Site Data", destructive: true) {
                    Haptics.click()
                    browser.clearSiteData(for: tab)
                    close()
                }
            }
        }
        .padding(.vertical, MenuMetrics.pad)
        .frame(width: 268)
        .popoverGround()
        .focusable(false)
        .focusEffectDisabled()
        .onAppear(perform: certify)
    }

    private func permissionRow(title: String, kind: CaptureChoices.Kind, origin: String) -> some View {
        HStack {
            Text(title)
                .font(MenuMetrics.font)
                .foregroundStyle(Color(nsColor: .labelColor))
            Spacer(minLength: 20)
            Menu {
                Button("Ask") { browser.setSitePermission(nil, kind: kind, origin: origin) }
                Button("Allow") { browser.setSitePermission(true, kind: kind, origin: origin) }
                    .disabled(kind == .notifications && !browser.prefs.siteNotifications)
                Button("Refuse") { browser.setSitePermission(false, kind: kind, origin: origin) }
            } label: {
                Text(CaptureChoices.choice(kind, origin: origin).title)
                    .font(MenuMetrics.font)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .focusable(false)
            .focusEffectDisabled()
        }
        .padding(.leading, MenuMetrics.text)
        .padding(.trailing, MenuMetrics.trailing)
        .frame(height: MenuMetrics.row)
    }

    private func certify() {
        guard let trust = tab.built?.serverTrust else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = SecTrustEvaluateWithError(trust, nil)
        }
    }
}

/// Observes the active tab's sampled header color and adapts toolbar text/icon contrast when `Match Page Color` is enabled.
struct ToolbarContrastModifier: ViewModifier {
    let tab: Tab?
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled, let tab {
            ObservedHost(tab: tab) { content }
        } else {
            content
        }
    }

    private struct ObservedHost<Inner: View>: View {
        @ObservedObject var tab: Tab
        let inner: () -> Inner

        var body: some View {
            if let scheme = ToolbarTint.adaptedScheme(for: tab, matchesPage: true) {
                inner().environment(\.colorScheme, scheme)
            } else {
                inner()
            }
        }
    }
}

/// Match the declared or sampled page header color cleanly so toolbar contrast
/// and surface tone follow the open page.
struct ToolbarTint: View {
    let tab: Tab?
    let wash: SpaceLook?

    static func adaptedScheme(for tab: Tab?, matchesPage: Bool) -> ColorScheme? {
        guard matchesPage, let tab, !tab.isBlank, !tab.shy, !tab.burner,
              let color = tab.toolbarThemeColor,
              let srgb = color.usingColorSpace(.sRGB) else { return nil }
        let lum = 0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent
        return lum < 0.52 ? .dark : .light
    }

    var body: some View {
        Group {
            if let tab, !tab.shy, !tab.burner {
                PageTint(tab: tab, wash: wash)
            } else {
                SpaceWash(look: wash)
            }
        }
        .allowsHitTesting(false)
    }

    private struct PageTint: View {
        @ObservedObject var tab: Tab
        let wash: SpaceLook?

        var body: some View {
            if !tab.isBlank, let color = tab.toolbarThemeColor {
                Color(nsColor: color)
                    .animation(.easeOut(duration: 0.16), value: color)
            } else {
                SpaceWash(look: wash)
            }
        }
    }
}
