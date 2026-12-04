import Foundation

public enum ShieldCore {
    public static let thirdPartyAdDomains = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com",
        "googletagservices.com", "google-analytics.com", "googletagmanager.com",
        "adservice.google.com", "pagead2.googlesyndication.com", "tpc.googlesyndication.com",
        "amazon-adsystem.com", "adnxs.com", "adsrvr.org", "criteo.com", "criteo.net",
        "taboola.com", "outbrain.com", "pubmatic.com", "rubiconproject.com",
        "openx.net", "smartadserver.com", "moatads.com", "scorecardresearch.com",
    ]

    public static func networkFilter(for domain: String) -> String {
        let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
        return "^https?://([^/]+\\.)?\(escaped)[:/]"
    }

    public static let soundCloudAudioAds = "^https?://api-v2\\.soundcloud\\.com(:[0-9]+)?/audio-ads"
    public static let soundCloudBoxes = [".bannerAd"]

    public static func thirdPartyRules(for domains: [String]) -> [[String: Any]] {
        domains.map { domain in
            ["trigger": ["url-filter": networkFilter(for: domain), "load-type": ["third-party"]],
             "action": ["type": "block"]]
        }
    }

    public static func soundCloudRules(sites: [String] = ["*soundcloud.com"]) -> [[String: Any]] {
        [
            ["trigger": ["url-filter": soundCloudAudioAds], "action": ["type": "block"]],
            ["trigger": ["url-filter": networkFilter(for: "adswizz.com"), "if-domain": sites], "action": ["type": "block"]],
            ["trigger": ["url-filter": networkFilter(for: "htlbid.com"), "if-domain": sites], "action": ["type": "block"]],
            ["trigger": ["url-filter": ".*", "if-domain": sites],
             "action": ["type": "css-display-none", "selector": soundCloudBoxes.joined(separator: ", ")]],
        ]
    }
}
