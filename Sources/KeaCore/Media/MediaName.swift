import Foundation

/// Names a video after its own file, for pages with more than one: "account-video-d3dd9b13….mp4" → "Account video".
public enum MediaName {
    /// Words that say which copy of a video a file is (size, device, format), not what is in it.
    static let copyWords: Set<String> = [
        "mobile", "desktop", "tablet", "phone", "small", "medium", "large", "hd", "sd", "uhd", "hq", "lq",
        "low", "high", "web", "min", "compressed", "optimized", "optimised", "final", "h264", "h265", "hevc",
        "av1", "vp9", "mp4", "webm", "1x", "2x", "3x",
    ]
    /// Names that say nothing about the video.
    static let emptyNames: Set<String> = ["video", "videos", "clip", "movie", "media", "file", "index", "master",
                                          "playlist", "videoplayback", "default", "output", "source", "main", "bg", "background"]

    /// A readable name from a file address, or nil when the file name says nothing.
    public static func fromFile(_ url: URL) -> String? {
        let stem = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? ""
        let words = stem.split(whereSeparator: { "-_. +".contains($0) }).map(String.init).filter { word in
            let lower = word.lowercased()
            if copyWords.contains(lower) { return false }
            if lower.range(of: #"^\d{3,4}p$"#, options: .regularExpression) != nil { return false }  // 1080p
            if lower.range(of: #"^\d{2,5}x\d{2,5}$"#, options: .regularExpression) != nil { return false }  // 1280x720
            if lower.range(of: #"^\d+$"#, options: .regularExpression) != nil, lower.count >= 3 { return false }  // 1400, 20261220
            if isHash(lower) { return false }
            return true
        }
        guard !words.isEmpty, !words.allSatisfy({ emptyNames.contains($0.lowercased()) }) else { return nil }
        let text = words.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// "d3dd9b1318284d437db6f2cdfa95f530", "a1B2c3D4e5F6g7H8": build tags, not words.
    static func isHash(_ word: String) -> Bool {
        let hex = word.range(of: #"^[0-9a-f]{8,}$"#, options: .regularExpression) != nil
        let mixed = word.count >= 16 && word.contains(where: \.isNumber) && word.contains(where: \.isLetter)
        return hex || mixed
    }
}
