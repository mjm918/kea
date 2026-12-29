import Foundation

/// When Kea asks to be the default browser: a day after the first start, and after a "Not Now" two more times,
/// each further apart. Then never again.
public enum DefaultAsk {
    static let day = 86_400.0
    static let waits = [day, 14 * day, 60 * day]

    /// - Parameters:
    ///   - times: how often the person said not now.
    ///   - last: when they said it, or when Kea was first started (seconds since 1970). 0: not known, from before.
    public static func due(times: Int, last: Double, now: Double) -> Bool {
        guard waits.indices.contains(times) else { return false }
        return now - last >= waits[times]
    }
}
