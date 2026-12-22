import Foundation

/// The name a site's saved answers are kept under ("may it use the camera?"): its whole origin, so a page on
/// another port, or over plain http, never inherits an answer given to a different one.
public enum SiteOrigin {
    /// A secure page on the usual port is just its name ("example.com"), which is also how older Keas saved
    /// it. Anything else keeps its scheme and port: "http://localhost:3000".
    /// - Parameter port: 0 when the address names none.
    public static func key(scheme: String, host: String, port: Int) -> String {
        let scheme = scheme.lowercased(), host = host.lowercased()
        guard !host.isEmpty else { return "" }
        if scheme == "https", port == 0 || port == 443 { return host }
        let usual = (scheme == "http" && port == 80) || port == 0
        return scheme + "://" + host + (usual ? "" : ":\(port)")
    }

    public static func key(_ url: URL?) -> String {
        guard let url, let host = url.host else { return "" }
        return key(scheme: url.scheme ?? "", host: host, port: url.port ?? 0)
    }

    /// The origin to hand back to the web engine for a saved name.
    public static func origin(of key: String) -> String { key.contains("://") ? key : "https://" + key }
}
