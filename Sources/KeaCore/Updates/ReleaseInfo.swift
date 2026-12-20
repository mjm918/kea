import Foundation

/// A Kea release on GitHub: its version, its notes and the files the updater and people download.
public struct ReleaseInfo: Sendable, Equatable {
    public var version: String
    public var notes: String
    public var page: URL?
    /// The app, zipped with Kea.app at the top. The updater takes this one.
    public var zip: URL?
    /// The installer people open.
    public var dmg: URL?

    public init(version: String, notes: String = "", page: URL? = nil, zip: URL? = nil, dmg: URL? = nil) {
        self.version = version; self.notes = notes; self.page = page; self.zip = zip; self.dmg = dmg
    }

    /// Reads GitHub's answer for a release (`/repos/<owner>/<repo>/releases/latest`).
    public static func parse(_ data: Data) throws -> ReleaseInfo {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else {
            throw ReleaseError("GitHub did not send a release.")
        }
        if json["draft"] as? Bool == true || json["prerelease"] as? Bool == true {
            throw ReleaseError("The newest release is not out yet.")
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard parts(version) != nil else { throw ReleaseError("The release \(tag) has no version number Kea understands.") }
        var info = ReleaseInfo(version: version, notes: json["body"] as? String ?? "",
                               page: (json["html_url"] as? String).flatMap(URL.init(string:)))
        let assets = (json["assets"] as? [[String: Any]] ?? []).compactMap { asset -> (String, URL)? in
            guard let name = asset["name"] as? String, let link = asset["browser_download_url"] as? String,
                  let url = URL(string: link), url.scheme == "https" || isLocal(url) else { return nil }
            return (name, url)
        }
        info.zip = pick(assets, exact: "Kea-\(version).zip", suffix: ".zip")
        info.dmg = pick(assets, exact: "Kea-\(version).dmg", suffix: ".dmg")
        return info
    }

    /// A stand-in release server on this Mac, for tests.
    static func isLocal(_ url: URL) -> Bool {
        url.scheme == "http" && (url.host == "127.0.0.1" || url.host == "localhost")
    }

    private static func pick(_ assets: [(String, URL)], exact: String, suffix: String) -> URL? {
        assets.first { $0.0 == exact }?.1 ?? assets.first { $0.0.hasPrefix("Kea-") && $0.0.hasSuffix(suffix) }?.1
    }

    /// "0.10.2" is newer than "0.9.9". Only numbers count; anything after a "-" is ignored.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let a = parts(candidate), let b = parts(current) else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    static func parts(_ version: String) -> [Int]? {
        let core = version.split(separator: "-", maxSplits: 1).first.map(String.init) ?? version
        let numbers = core.split(separator: ".").map { Int($0) }
        guard !numbers.isEmpty, numbers.count <= 4, numbers.allSatisfy({ $0 != nil }) else { return nil }
        return numbers.map { $0! }
    }
}

public struct ReleaseError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
