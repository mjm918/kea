import Foundation

/// A picture written into a page itself, as in `<link rel="icon" href="data:image/svg+xml,…">`. Read by hand:
/// `URL` writes a "%" again when the address also holds a space or a quote, and then the picture is no picture.
public enum InlinePicture {
    /// Longer than any icon. A page can write what it likes here.
    static let longest = 2_000_000

    /// The picture's bytes. Nil when `address` is no such address, holds something else, or nothing.
    public static func data(from address: String) -> Data? {
        guard address.utf8.count <= longest, address.prefix(5).lowercased() == "data:", let comma = address.firstIndex(of: ",") else { return nil }
        let kind = address[address.index(address.startIndex, offsetBy: 5)..<comma].split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard kind.first?.hasPrefix("image/") == true else { return nil }
        // As in any address, what follows a "#" is not part of it.
        let bytes = plain(address[address.index(after: comma)...].prefix { $0 != "#" }.utf8)
        guard kind.last == "base64" else { return bytes.isEmpty ? nil : bytes }
        // The "=" at the end may be left out.
        var letters = bytes.filter { !" \t\r\n=".utf8.contains($0) }
        letters.append(contentsOf: Array(repeating: UInt8(ascii: "="), count: (4 - letters.count % 4) % 4))
        guard let data = Data(base64Encoded: letters), !data.isEmpty else { return nil }
        return data
    }

    /// Every %XX as its byte. A "%" with no number behind it stays as it is.
    private static func plain(_ text: Substring.UTF8View) -> Data {
        let all = Array(text)
        func digit(_ i: Int) -> UInt8? {
            guard all.indices.contains(i) else { return nil }
            switch all[i] {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): return all[i] - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): return all[i] - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): return all[i] - UInt8(ascii: "A") + 10
            default: return nil
            }
        }
        var out = Data(capacity: all.count)
        var i = 0
        while i < all.count {
            if all[i] == UInt8(ascii: "%"), let high = digit(i + 1), let low = digit(i + 2) {
                out.append(high * 16 + low)
                i += 3
            } else {
                out.append(all[i])
                i += 1
            }
        }
        return out
    }
}
