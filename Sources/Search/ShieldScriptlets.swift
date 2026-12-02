import Foundation
import WebKit

// uBO-style page scriptlets and anti-adblock / sponsored-card cleaner, part of Shield.
//
// Runs in the page's own world at document start (or document end for DOM cleanup)
// only while Shield is enabled and not paused for the site. Like YouTubeAds.swift
// and AdWalls.swift, it executes zero dynamic strings (no eval / no Function),
// registers no message handlers, and leaves no Search globals behind.

enum ShieldScriptlets {
    @MainActor
    static func scripts(for host: String?, enabled: Bool) -> [WKUserScript] {
        guard Shield.shared.enabled, enabled, !Shield.shared.isPaused(on: host) else { return [] }
        return [
            Armed.script(corePageScript(), .atDocumentStart, mainFrameOnly: false, in: .page),
            Armed.script(cosmeticCleanerScript(), .atDocumentEnd, mainFrameOnly: true, in: Web.world),
        ]
    }

    /// Page-world scriptlet primitives:
    /// 1. Safe anti-adblock bait stubs (BlockAdBlock / FuckAdBlock / canRunAds) on non-Google/YouTube hosts.
    /// 2. Popunder & rapid duplicate window.open guard.
    private static func corePageScript() -> String {
        """
        (function () {
          'use strict';
          var host = (location.hostname || '').toLowerCase();
          if (!host) return;
          var define = Object.defineProperty;

          // 1. Neutralize common BlockAdBlock / FuckAdBlock / canRunAds anti-adblock checks
          //    without touching Google / YouTube / cloud auth domains.
          var skipStub = /(?:^|\\.)(youtube\\.com|youtu\\.be|google\\.com|accounts\\.google\\.com|github\\.com|apple\\.com)$/.test(host);
          if (!skipStub) {
            try {
              if (window.canRunAds === undefined) {
                define(window, 'canRunAds', { get: function () { return true; }, set: function () {}, configurable: true });
              }
            } catch (e) {}
            try {
              if (window.isAdBlockActive === undefined) {
                define(window, 'isAdBlockActive', { get: function () { return false; }, set: function () {}, configurable: true });
              }
            } catch (e) {}
            try {
              var noop = function () { return this; };
              var babStub = {
                onDetected: noop,
                onNotDetected: function (fn) { try { if (typeof fn === 'function') setTimeout(fn, 0); } catch (e) {} return this; },
                on: function (detected, fn) { if (!detected && typeof fn === 'function') try { setTimeout(fn, 0); } catch (e) {} return this; },
                check: function () { return false; },
                emitEvent: noop,
                clearEvent: noop,
                setOption: noop
              };
              ['blockAdBlock', 'fuckAdBlock', 'sniffAdBlock'].forEach(function (name) {
                if (window[name] === undefined) {
                  define(window, name, { get: function () { return babStub; }, set: function () {}, configurable: true });
                }
              });
            } catch (e) {}
          }

          // 2. Popunder / burst window.open guard (stops rapid multi-tab ad hijacks).
          try {
            var origOpen = window.open;
            if (typeof origOpen === 'function') {
              var lastOpen = 0, burst = 0;
              window.open = function (url, target, features) {
                var now = Date.now();
                if (now - lastOpen < 600) {
                  burst += 1;
                  if (burst >= 2) return null;
                } else {
                  burst = 0;
                }
                lastOpen = now;
                return Reflect.apply(origOpen, this, arguments);
              };
            }
          } catch (e) {}
        })();
        """
    }

    /// Search-world DOM cleaner for first-party sponsored feed cards that bypass
    /// static CSS selectors (X/Twitter "Ad", LinkedIn "Promoted", Reddit sponsored).
    private static func cosmeticCleanerScript() -> String {
        """
        (function () {
          'use strict';
          var host = (location.hostname || '').toLowerCase();
          var isTwitter = host === 'x.com' || host === 'twitter.com' || host.endsWith('.x.com') || host.endsWith('.twitter.com');
          var isLinkedIn = host === 'linkedin.com' || host.endsWith('.linkedin.com');
          var isReddit = host === 'reddit.com' || host.endsWith('.reddit.com');
          if (!isTwitter && !isLinkedIn && !isReddit) return;

          function hide(el) {
            if (el && el.style && el.style.display !== 'none') {
              el.style.setProperty('display', 'none', 'important');
            }
          }

          function sweep() {
            if (isTwitter) {
              var tweets = document.querySelectorAll('article[data-testid="tweet"]:not([data-search-clean])');
              for (var i = 0; i < tweets.length; i++) {
                var t = tweets[i];
                t.setAttribute('data-search-clean', '1');
                var spans = t.querySelectorAll('div[dir="ltr"] > span');
                for (var j = 0; j < spans.length; j++) {
                  var txt = (spans[j].textContent || '').trim();
                  if (txt === 'Ad' || txt === 'Promoted') {
                    hide(t.closest('[data-testid="cellInnerDiv"]') || t);
                    break;
                  }
                }
              }
            } else if (isLinkedIn) {
              var posts = document.querySelectorAll('.feed-shared-update-v2:not([data-search-clean]), div[data-urn^="urn:li:activity:"]:not([data-search-clean])');
              for (var k = 0; k < posts.length; k++) {
                var p = posts[k];
                p.setAttribute('data-search-clean', '1');
                var meta = p.querySelectorAll('.update-components-actor__sub-description, span[aria-hidden="true"]');
                for (var m = 0; m < meta.length; m++) {
                  if ((meta[m].textContent || '').trim() === 'Promoted') {
                    hide(p);
                    break;
                  }
                }
              }
            } else if (isReddit) {
              var ads = document.querySelectorAll('shreddit-ad-post:not([data-search-clean]), shreddit-comments-page-ad:not([data-search-clean]), shreddit-sidebar-ad:not([data-search-clean]), [data-before-content="advertisement"]:not([data-search-clean])');
              for (var r = 0; r < ads.length; r++) {
                ads[r].setAttribute('data-search-clean', '1');
                hide(ads[r]);
              }
            }
          }

          sweep();
          var timer = null;
          var obs = new MutationObserver(function () {
            if (timer) return;
            timer = setTimeout(function () { timer = null; sweep(); }, 350);
          });
          if (document.body) obs.observe(document.body, { childList: true, subtree: true });
        })();
        """
    }
}
