import Foundation

/// Safety rules for background preloading of the address bar's top hit.
///
/// Preloading starts at most one background view for a destination the user
/// would navigate to anyway when pressing Return (either a search or a plain
/// history/bookmark/known URL). Private tabs, raw unvisited URLs, URLs with
/// credentials/queries/fragments/secret-like path tokens, and searches that
/// fail `EngineSuggest.sendable` are never preloaded so keystrokes never leak
/// secrets or trigger unintended side effects before Enter.
enum TopHitPreload {
    /// Delay before creating and loading the background WebView so rapid
    /// typing does not thrash WebContent processes on intermediate prefixes.
    static let pause: Duration = .milliseconds(120)

    /// Whether `url` is a plain history/bookmark/known destination safe to
    /// preload: http(s), non-empty host, no user/password, no query or
    /// fragment, and no path segment shaped like a token or key.
    static func isPlainDestination(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.percentEncodedQuery == nil, parts.percentEncodedFragment == nil
        else { return false }
        let segments = url.pathComponents.filter { $0 != "/" }
        return !segments.contains { EngineSuggest.secretLike($0) }
    }

    /// Whether a search URL constructed for `query` is safe to preload:
    /// https (or loopback in tests), no credentials, and the query words
    /// themselves pass `EngineSuggest.sendable` (never secrets, emails, paths,
    /// or addresses).
    static func isSafeSearch(_ url: URL, query: String) -> Bool {
        guard EngineSuggest.sendable(query),
              let scheme = url.scheme?.lowercased(),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil
        else { return false }
        if scheme == "https" { return true }
        return Store.testing && scheme == "http" && ["127.0.0.1", "localhost"].contains(host)
    }
}
