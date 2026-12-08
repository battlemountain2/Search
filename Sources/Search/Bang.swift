import Foundation

/// DuckDuckGo-style `!bang` shortcuts typed at the start of the address field
/// (e.g. `!yt cats`, `!w swift`). Curated built-in list reusing `SiteSearch`
/// and `Engine` templates where they exist; never fires for URLs or hashbangs.
@MainActor
struct Bang: Equatable {
    let trigger: String
    let aliases: [String]
    let name: String
    let host: String
    let template: String

    func url(for query: String) -> URL? {
        Engine.url(for: query, template: template)
    }

    static let builtIn: [Bang] = {
        @MainActor func site(_ host: String) -> SearchSite? {
            SiteSearch.builtIn.first { $0.host == host }
        }
        @MainActor func fromSite(_ trigger: String, aliases: [String] = [], host: String,
                      fallbackName: String, fallbackTemplate: String) -> Bang {
            let found = site(host)
            return Bang(
                trigger: trigger,
                aliases: aliases,
                name: found?.name ?? fallbackName,
                host: found?.host ?? host,
                template: found?.template ?? fallbackTemplate
            )
        }
        let amazonSite = SiteSearch.builtIn.first { $0.name == "Amazon" }
        return [
            fromSite("g", host: "google.com", fallbackName: "Google",
                     fallbackTemplate: "https://www.google.com/search?q=%s"),
            Bang(trigger: "gi", aliases: [], name: "Google Images", host: "google.com",
                 template: "https://www.google.com/search?tbm=isch&q=%s"),
            fromSite("maps", aliases: ["gm"], host: "google.com/maps", fallbackName: "Google Maps",
                     fallbackTemplate: "https://www.google.com/maps/search/%s"),
            fromSite("yt", aliases: ["youtube"], host: "youtube.com", fallbackName: "YouTube",
                     fallbackTemplate: "https://www.youtube.com/results?search_query=%s"),
            fromSite("w", aliases: ["wiki"], host: "wikipedia.org", fallbackName: "Wikipedia",
                     fallbackTemplate: "https://en.wikipedia.org/w/index.php?search=%s"),
            fromSite("gh", aliases: ["github"], host: "github.com", fallbackName: "GitHub",
                     fallbackTemplate: "https://github.com/search?q=%s"),
            fromSite("so", host: "stackoverflow.com", fallbackName: "Stack Overflow",
                     fallbackTemplate: "https://stackoverflow.com/search?q=%s"),
            fromSite("mdn", host: "developer.mozilla.org", fallbackName: "MDN",
                     fallbackTemplate: "https://developer.mozilla.org/search?q=%s"),
            fromSite("r", aliases: ["reddit"], host: "reddit.com", fallbackName: "Reddit",
                     fallbackTemplate: "https://www.reddit.com/search/?q=%s"),
            fromSite("x", aliases: ["twitter"], host: "x.com", fallbackName: "X",
                     fallbackTemplate: "https://x.com/search?q=%s"),
            Bang(
                trigger: "amzn",
                aliases: ["a"],
                name: amazonSite?.name ?? "Amazon",
                host: amazonSite?.host ?? "amazon.com",
                template: amazonSite?.template ?? "https://www.amazon.com/s?k=%s"
            ),
            fromSite("imdb", host: "imdb.com", fallbackName: "IMDb",
                     fallbackTemplate: "https://www.imdb.com/find/?q=%s"),
            fromSite("spotify", host: "open.spotify.com", fallbackName: "Spotify",
                     fallbackTemplate: "https://open.spotify.com/search/%s"),
            fromSite("chatgpt", aliases: ["gpt"], host: "chatgpt.com", fallbackName: "ChatGPT",
                     fallbackTemplate: "https://chatgpt.com/?q=%s"),
            fromSite("claude", host: "claude.ai", fallbackName: "Claude",
                     fallbackTemplate: "https://claude.ai/new?q=%s"),
            fromSite("pplx", aliases: ["perplexity"], host: "perplexity.ai", fallbackName: "Perplexity",
                     fallbackTemplate: "https://www.perplexity.ai/search?q=%s"),
            Bang(trigger: "ddg", aliases: [], name: Engine.duckduckgo.title, host: "duckduckgo.com",
                 template: Engine.duckduckgo.template(custom: "")),
            Bang(trigger: "kagi", aliases: [], name: Engine.kagi.title, host: "kagi.com",
                 template: Engine.kagi.template(custom: "")),
            Bang(trigger: "npm", aliases: [], name: "npm", host: "npmjs.com",
                 template: "https://www.npmjs.com/search?q=%s"),
            Bang(trigger: "hn", aliases: [], name: "Hacker News", host: "hn.algolia.com",
                 template: "https://hn.algolia.com/?q=%s"),
        ]
    }()

    private static let byTrigger: [String: Bang] = {
        var map: [String: Bang] = [:]
        for bang in builtIn {
            map[bang.trigger.lowercased()] = bang
            for alias in bang.aliases {
                map[alias.lowercased()] = bang
            }
        }
        return map
    }()

    /// Matches a leading `!xxx query` at the start of typed text.
    /// Returns nil for addresses (including hashbang `#!` URLs), unknown bangs,
    /// or when no query follows the bang token.
    static func match(_ typed: String, among bangs: [Bang]? = nil) -> (bang: Bang, query: String)? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("!"), Address.file(from: trimmed) == nil, Address.url(from: trimmed) == nil else {
            return nil
        }
        guard let space = trimmed.firstIndex(where: \.isWhitespace) else { return nil }
        let token = trimmed[trimmed.index(after: trimmed.startIndex)..<space].lowercased()
        guard !token.isEmpty, token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return nil
        }
        let rest = trimmed[trimmed.index(after: space)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else { return nil }
        let found: Bang? = if let bangs {
            bangs.first {
                $0.trigger.caseInsensitiveCompare(token) == .orderedSame
                    || $0.aliases.contains { $0.caseInsensitiveCompare(token) == .orderedSame }
            }
        } else {
            byTrigger[token]
        }
        guard let found else { return nil }
        return (found, rest)
    }

    /// True whenever typed text begins with bang syntax (`!xxx` or `!xxx query`)
    /// and is not an address, so engine suggestions never fire for bang input.
    static func isBangInput(_ typed: String) -> Bool {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("!"), Address.file(from: trimmed) == nil, Address.url(from: trimmed) == nil else {
            return false
        }
        let first = trimmed.prefix(while: { !$0.isWhitespace })
        let token = first.dropFirst()
        return !token.isEmpty && token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}
