import WebKit

/// The glass under the page as well as around it, for the few sites whose
/// own ground can be given up without losing the page: a stylesheet takes
/// the site's background away, and the web view stops drawing one of its
/// own (see Tab.arm), so GlassPanes never cuts its hole and the ground
/// runs wall to wall. A prototype: YouTube only, and only while the glass
/// itself is on. The shape this wants in the end is per-site sheets living
/// outside the core (see Prototype/glass-bleed.md); what belongs here is
/// the hook, not the taste.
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
        guard Shared.prefs.glass, Shared.prefs.glassBleed, knows(host) else { return nil }
        return page
    }

    /// The native half: a bleeding page's web view draws no background of
    /// its own, and the colour under the page is clear, so what is behind
    /// the window is what the page sits on. Given back to any page that
    /// isn't bleeding, but only on a view this bled: Dusk keeps an
    /// under-page colour of its own, and the two don't fight over it.
    private static weak var bled: PageView?

    static func apply(_ on: Bool, to web: PageView?) {
        guard let web else { return }
        if on {
            web.setValue(false, forKey: "drawsBackground")
            web.underPageBackgroundColor = .clear
            bled = web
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
