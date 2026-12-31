import CryptoKit
import Foundation

/// Where Nests are kept: a file for each, and one folder for the pictures on them. A picture is named after what is
/// in it, so one that is on two Nests is kept once.
public struct NestFiles: Sendable {
    public let folder: URL
    public var pictures: URL { folder.appendingPathComponent("pictures", isDirectory: true) }

    public init(folder: URL) { self.folder = folder }

    /// The biggest picture a Nest takes.
    public static let maxPicture = 20_000_000

    /// An id that is safe as a file's name.
    public static func isPlain(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 80 && !name.hasPrefix(".") && name.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_" || $0 == "."
        }
    }

    private func file(_ id: String) -> URL { folder.appendingPathComponent(id + ".json") }

    public static func encoded(_ nest: Nest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(nest)
    }

    /// Every Nest in the folder, and the names of files that could not be read: those are left alone.
    public func readAll() -> (nests: [Nest], unread: [String]) {
        var nests: [Nest] = [], unread: [String] = []
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names.sorted() where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)), let nest = try? JSONDecoder().decode(Nest.self, from: data), nest.id == id else {
                unread.append(id)
                continue
            }
            nests.append(nest)
        }
        return (nests, unread)
    }

    public func write(_ nest: Nest) throws {
        guard Self.isPlain(nest.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encoded(nest).write(to: file(nest.id), options: .atomic)
    }

    public func remove(_ id: String) {
        guard Self.isPlain(id) else { return }
        try? FileManager.default.removeItem(at: file(id))
    }

    // MARK: Pictures

    public static func pictureName(_ data: Data, type: String) -> String {
        SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() + "." + type
    }

    /// Keeps a picture and says what it is called from now on.
    public func keep(_ data: Data, type: String) throws -> String {
        guard data.count <= Self.maxPicture, Self.isPlain("a." + type) else { throw CocoaError(.fileWriteOutOfSpace) }
        let name = Self.pictureName(data, type: type)
        let place = pictures.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: place.path) { return name }
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        try data.write(to: place, options: .atomic)
        return name
    }

    public func picture(_ name: String) -> URL? {
        guard Self.isPlain(name) else { return nil }
        return pictures.appendingPathComponent(name)
    }

    /// Deletes pictures no Nest uses any more and that have lain there for a while: one just taken off can come back
    /// with undo.
    public func sweep(used: Set<String>, older than: TimeInterval = 30 * 86_400, now: Date = Date()) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: pictures.path)) ?? [] where !used.contains(name) && Self.isPlain(name) {
            let place = pictures.appendingPathComponent(name)
            let date = (try? FileManager.default.attributesOfItem(atPath: place.path)[.modificationDate]) as? Date ?? now
            if now.timeIntervalSince(date) > than { try? FileManager.default.removeItem(at: place) }
        }
    }
}
