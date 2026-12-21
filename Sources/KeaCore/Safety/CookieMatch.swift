import Foundation

/// Which of a tab's cookies may go with a request Kea makes itself, outside the web view.
/// The rules a browser keeps: the cookie's site, its path, and never a Secure cookie over plain http.
public enum CookieMatch {
    public static func cookies(_ all: [HTTPCookie], for url: URL) -> [HTTPCookie] {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return [] }
        let path = url.path.isEmpty ? "/" : url.path
        return all.filter { cookie in
            let domain = cookie.domain.lowercased()
            let rightSite = host == domain || (domain.hasPrefix(".") && (host.hasSuffix(domain) || host == String(domain.dropFirst())))
            let safeLine = !cookie.isSecure || scheme == "https"
            return rightSite && safeLine && covers(cookie.path, path)
        }
    }

    /// A cookie for "/docs" goes with "/docs" and "/docs/a.pdf", not with "/docsmore".
    static func covers(_ cookiePath: String, _ path: String) -> Bool {
        let cookiePath = cookiePath.isEmpty ? "/" : cookiePath
        guard path.hasPrefix(cookiePath) else { return false }
        return path.count == cookiePath.count || cookiePath.hasSuffix("/") || path.dropFirst(cookiePath.count).hasPrefix("/")
    }

    /// The request to follow a redirect with. Cookies picked for the first address go no further than
    /// that same site: a redirect to another host, or one that drops from https to http, carries none.
    public static func redirected(_ request: URLRequest, from first: URL?, cookies all: [HTTPCookie]) -> URLRequest {
        var next = request
        next.setValue(nil, forHTTPHeaderField: "Cookie")
        guard let first, let to = request.url,
              first.host?.lowercased() == to.host?.lowercased(), first.port == to.port,
              !(first.scheme?.lowercased() == "https" && to.scheme?.lowercased() != "https") else { return next }
        for (name, value) in HTTPCookie.requestHeaderFields(with: cookies(all, for: to)) { next.setValue(value, forHTTPHeaderField: name) }
        return next
    }
}
