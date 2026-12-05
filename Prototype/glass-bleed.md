# Glass under pages: spec and prototype notes

Written by Kuru in the `glass-chrome` worktree, 2026-12-04, for Brayan to
judge before anything is committed. Nothing here is merged or shipped.

## The two layers

The Zen look that prompted this is two features wearing one coat:

1. **Chrome glass.** The window's own furniture (sidebar, tab column,
   toolbar, the gaps around the page) is a native material, and the
   desktop shows through it, blurred. Search already has this, and has it
   natively: `GlassGround`/`GlassPanes` in Glass.swift, the `window.glass`
   preference, Frosted and Liquid styles, Transparency and Grain sliders.
2. **Page bleed.** The web page's own background is taken away, so the
   glass runs *under* the page too and the transparency never stops at
   the page's edge. This is not a window feature. It is per-site CSS:
   the site's background surfaces are made transparent, and the web view
   is told not to paint a ground of its own.

Zen gets layer 2 from CSS mods (userContent and friends). That is the
right shape for Search too: the taste is per-site, fragile, and changes
when sites redesign. Core should own the hook; sheets should live
outside it.

## What the core already had

More than expected. `GlassPanes.opaquePage` only cuts its hole for a
page whose web view draws its own background (`drawsBackground` not
false). A page that gives its ground up gets whole glass behind it with
no further work: the machinery was already bleed-ready, it was only
never fed a transparent page. Per-host document-start scripts are also
an established pattern (Dusk, Shield scriptlets, YouTubeAds).

## What the prototype adds (this branch, uncommitted)

- `Sources/Search/GlassBleed.swift`: the hook. For a known host it
  returns a document-start script that installs a small stylesheet, and
  `apply(_:to:)` flips the web view's `drawsBackground` and clears its
  under-page colour, restoring both for any page that isn't bleeding
  (tracked per view, so it never stomps Dusk's under-page colour).
- One call site in `Tab.arm`, beside the other per-host scripts.
- A preference, `window.glass.bleed` ("Glass under pages", under the
  Glass settings, shown only while Glass is on). Prototype scope:
  YouTube only, and only while Glass itself is on.
- The YouTube sheet: app shell, page manager and watch surfaces go
  transparent and the base-background variables with them; the masthead
  and guide keep a smoked pane (rgba(12,12,12,0.55)) so the page's own
  chrome stays readable over a bright wallpaper.

## Trying it

Build this worktree, run it, turn on Glass, then "Glass under pages",
and open YouTube. Theater mode and the regular watch page both bleed.
Turn the preference off and reload: the page's ground comes back.

## The production shape, if it earns one

- Sheets as data, not code in the core target: one small file per site,
  loaded the way Shield's scriptlets are, or carried by an extension
  through the WebExtension shims. Core keeps only the hook: transparent
  web view, under-page colour arbitration, and the script slot in
  `Tab.arm`.
- A per-site toggle list, not one global switch: bleed is right for
  media pages and wrong for reading pages.
- Arbitration with Dusk written down: both features touch the page's
  ground and its under-page colour. One owner per page, decided by a
  rule, not by call order.
- A legibility floor: where a sheet clears a surface that carries text,
  it owes that surface a smoked pane or a minimum tint, the way the
  prototype's masthead does.

## Known costs and open questions

- Compositing: the glass panes blend behind the window; a bleeding page
  puts live video over them full-time. App.swift already warns that a
  page sliding under chrome "costs a compositing pass"; this spends it
  constantly. Watch battery and thermals on the M1 Pro before calling
  it good.
- Single-page apps: the style is installed at document start and
  persists across in-page navigations, but a site that repaints its
  background from script after load can re-cover the glass. YouTube
  doesn't today; others will.
- Elements painted on canvas or in cross-origin frames keep their own
  ground. Embeds stay solid, which reads fine (a solid card on glass),
  but it is a look, not an accident.
- Full screen: glass is off in full screen by design today, so bleed
  has nothing to sit on there. Unchanged by this prototype.
