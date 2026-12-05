import WebKit

/// The glass under the page as well as around it, for the few sites whose
/// own ground can be given up without losing the page: a stylesheet takes
/// the site's background away, and the web view stops drawing one of its
/// own (see Tab.arm), so GlassPanes never cuts its hole and the ground
/// runs wall to wall. A prototype: YouTube only, and only while the glass
/// itself is on. The shape this wants in the end is per-site sheets living
/// outside the core (see Prototype/glass-bleed.md); what belongs here is
/// the hook, not the taste.

/// Temporary NS-018 diagnostics: appends one line per call to
/// /tmp/search-glass-debug.log so the fleet can read the bleed's live
/// decisions over SSH. Debug branch only; never for the prototype branch.
func glassDebug(_ s: String) {
    let line = "\(Date()) \(s)\n"
    let url = URL(fileURLWithPath: "/tmp/search-glass-debug.log")
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile()
        if let d = line.data(using: .utf8) { h.write(d) }
        try? h.close()
    } else {
        try? line.write(to: url, atomically: true, encoding: .utf8)
    }
}

enum GlassBleed {
    /// Sites the prototype knows, by host suffix.
    private static let hosts = ["youtube.com"]

    static func knows(_ host: String?) -> Bool {
        guard let host else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// The document-start script that gives the site's ground up, or nil
    /// when this page keeps its own: glass off, bleed off, or a site the
    /// prototype doesn't know.
    @MainActor static func script(for host: String?) -> String? {
        let ok = Shared.prefs.glass && Shared.prefs.glassBleed && knows(host)
        glassDebug("script(for: \(host ?? "nil")) glass=\(Shared.prefs.glass) bleed=\(Shared.prefs.glassBleed) knows=\(knows(host)) -> \(ok ? "SHEET" : "nil")")
        guard ok else { return nil }
        return page
    }

    /// The native half: a bleeding page's web view draws no background of
    /// its own, and the colour under the page is clear, so what is behind
    /// the window is what the page sits on. Given back to any page that
    /// isn't bleeding, but only on a view this bled: Dusk keeps an
    /// under-page colour of its own, and the two don't fight over it.
    private static weak var bled: PageView?

    /// Whether this view is the one currently bleeding. The stage's
    /// backing pass (PaneStage) turns every page's background back on as
    /// a rearrangement settles; a bleeding page's stays off, or the bleed
    /// dies half a second after the first rearrangement.
    static func keeps(_ web: WKWebView) -> Bool { (bled as WKWebView?) === web }

    static func apply(_ on: Bool, to web: PageView?) {
        guard let web else { return }
        if on {
            web.setValue(false, forKey: "drawsBackground")
            web.underPageBackgroundColor = .clear
            bled = web
            glassDebug("apply(on) view=\(ObjectIdentifier(web)) drawsBackground now \(String(describing: web.value(forKey: "drawsBackground"))) underPage=\(String(describing: web.underPageBackgroundColor))")
        } else if bled === web {
            web.setValue(true, forKey: "drawsBackground")
            web.underPageBackgroundColor = nil
            bled = nil
        }
    }

    /// YouTube's ground lives on its app shell and page manager, with the
    /// masthead and the guide painted over it. The shell goes clear; the
    /// masthead and guide keep a smoked pane of their own, so the page's
    /// chrome stays readable over whatever the window shows through.
    private static let page = """
        (function () {
          var css = [
            'html, body, ytd-app, ytd-page-manager, ytd-watch-flexy, #page-manager, #content { background: transparent !important; }',
            'html { --yt-spec-base-background: transparent !important; --yt-app-background: transparent !important; }',
            'ytd-masthead, #masthead-container, ytd-guide-renderer, #guide-inner { background: rgba(12, 12, 12, 0.55) !important; }',
            '#chips-wrapper, ytd-feed-filter-chip-bar-renderer { background: transparent !important; }'
          ].join('\\n');
          function install() {
            if (document.getElementById('search-glass-bleed')) { return; }
            var style = document.createElement('style');
            style.id = 'search-glass-bleed';
            style.textContent = css;
            (document.head || document.documentElement).appendChild(style);
          }
          install();
          document.addEventListener('DOMContentLoaded', install);
        })();
        """
}
