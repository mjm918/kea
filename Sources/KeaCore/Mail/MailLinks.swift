import Foundation

/// Tidies web addresses found in mail.
public enum MailLinks: Sendable {
    /// Parameters that only follow the reader around. Compared in small letters.
    private static let trackingNames: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid",
        "igshid", "igsh", "li_fat_id", "mc_eid", "mc_cid", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp",
        "hsctatracking", "mkt_tok", "vero_id", "vero_conv", "oly_enc_id", "oly_anon_id", "_openstat",
        "wickedid", "ml_subscriber", "ml_subscriber_hash", "rb_clickid", "srsltid", "_ga", "_gl",
        "ck_subscriber_id", "s_cid", "_ke", "_kx", "mbid",
    ]

    /// True for a parameter name that only tracks: `utm_…` and the fixed list above.
    public static func isTracking(_ name: String) -> Bool {
        let plain = (name.removingPercentEncoding ?? name).lowercased()
        return plain.hasPrefix("utm_") || trackingNames.contains(plain)
    }

    /// The same web address without tracking parameters (utm_*, fbclid, gclid, mc_eid and friends).
    /// Nothing else changes: the other parameters keep their order and spelling, and the part after "#" stays.
    /// Addresses that are not http or https come back as they are.
    public static func clean(_ url: URL) -> URL {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = parts.percentEncodedQuery, !query.isEmpty else { return url }
        let pieces = query.split(separator: "&", omittingEmptySubsequences: false)
        let kept = pieces.filter { piece in
            let name = piece.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return !isTracking(name)
        }
        guard kept.count != pieces.count else { return url }
        parts.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        return parts.url ?? url
    }
}
