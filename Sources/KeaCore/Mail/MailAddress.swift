import Foundation

/// One person in a From, To or Cc line: the name shown and the mail address.
public struct MailAddress: Sendable, Hashable, Codable {
    /// The name as people read it. Empty when the line had only an address.
    public var name: String
    /// The address, like "ana@example.com". Empty when a broken line had only a name.
    public var address: String

    public init(name: String = "", address: String) {
        self.name = name
        self.address = address
    }

    /// The part after the "@", in lower case. Empty when there is none.
    public var domain: String {
        guard let at = address.lastIndex(of: "@") else { return "" }
        return address[address.index(after: at)...].lowercased()
    }

    /// The address in lower case, for telling whether two addresses are the same.
    public var key: String { address.lowercased() }

    /// The name, or the address when there is no name. For a list row.
    public var label: String { name.isEmpty ? address : name }

    /// "Ana Lim <ana@example.com>", or only the address when there is no name.
    public var display: String {
        if name.isEmpty { return address }
        if address.isEmpty { return name }
        return "\(name) <\(address)>"
    }

    /// The first address in a header value, if it has one.
    public static func parse(_ raw: String) -> MailAddress? { parseList(raw).first }

    /// Every address in a From, To, Cc or Reply-To value as it was written.
    /// Reads quoted names, comments, groups ("Team: a@x, b@x;"), encoded names and lists split by ";".
    public static func parseList(_ raw: String) -> [MailAddress] {
        let chars = Array(raw)
        let n = chars.count
        var found: [MailAddress] = []
        var words = ""
        var angle: String?
        var comment = ""
        var i = 0

        // Ends the address being read and keeps it when it holds anything.
        func close() {
            defer {
                words = ""
                angle = nil
                comment = ""
            }
            var name = tidy(MIMEHeader.decodeWords(words))
            var address = ""
            if let inside = angle {
                address = inside.filter { !$0.isWhitespace }
                // An old style route: <@relay.example:ana@example.com>
                if address.hasPrefix("@"), let colon = address.lastIndex(of: ":") {
                    address = String(address[address.index(after: colon)...])
                }
            } else if name.contains("@") {
                // No angle brackets: the word with the "@" is the address, the rest is the name.
                var bits = name.split(separator: " ").map(String.init)
                let spot = bits.lastIndex(where: { $0.contains("@") }) ?? 0
                address = bits.remove(at: spot)
                name = bits.joined(separator: " ")
            }
            if name.isEmpty, !address.isEmpty { name = tidy(MIMEHeader.decodeWords(comment)) }
            if name.count > 2, name.hasPrefix("'"), name.hasSuffix("'") { name = String(name.dropFirst().dropLast()) }
            if name.lowercased() == address.lowercased() { name = "" }
            if name.isEmpty, address.isEmpty { return }
            found.append(MailAddress(name: name, address: address))
        }

        while i < n {
            let c = chars[i]
            if c == "\"" {
                i += 1
                while i < n, chars[i] != "\"" {
                    if chars[i] == "\\", i + 1 < n { i += 1 }
                    words.append(chars[i])
                    i += 1
                }
                i += 1
                continue
            }
            if c == "(" {
                var depth = 1
                var inside = ""
                i += 1
                while i < n, depth > 0 {
                    if chars[i] == "\\", i + 1 < n {
                        i += 1
                        inside.append(chars[i])
                    } else if chars[i] == "(" {
                        depth += 1
                        inside.append("(")
                    } else if chars[i] == ")" {
                        depth -= 1
                        if depth > 0 { inside.append(")") }
                    } else {
                        inside.append(chars[i])
                    }
                    i += 1
                }
                comment = inside
                continue
            }
            if c == "<" {
                var inside = ""
                i += 1
                while i < n, chars[i] != ">" {
                    inside.append(chars[i])
                    i += 1
                }
                i += 1
                angle = inside
                continue
            }
            if c == "[" {
                // A host given as a number, like ana@[192.0.2.1]: nothing inside is a separator.
                while i < n, chars[i] != "]" {
                    words.append(chars[i])
                    i += 1
                }
                if i < n {
                    words.append("]")
                    i += 1
                }
                continue
            }
            if c == "=", i + 1 < n, chars[i + 1] == "?", let end = encodedWordEnd(chars, from: i) {
                // An encoded word goes through whole, even when it holds a comma it should not.
                words += String(chars[i..<end])
                i = end
                continue
            }
            if c == "," || c == ";" {
                close()
            } else if c == ":", angle == nil {
                // The name of a group ends here; its members follow.
                words = ""
            } else {
                words.append(c)
            }
            i += 1
        }
        close()
        return found
    }

    /// Where the encoded word ("=?charset?B?text?=") that starts at `start` ends.
    private static func encodedWordEnd(_ chars: [Character], from start: Int) -> Int? {
        let n = chars.count
        var j = start + 2
        while j < n, chars[j] != "?" {
            if chars[j].isWhitespace { return nil }
            j += 1
        }
        guard j + 2 < n, chars[j + 2] == "?" else { return nil }
        var k = j + 3
        while k + 1 < n {
            if chars[k] == "?", chars[k + 1] == "=" { return k + 2 }
            if chars[k].isNewline { return nil }
            k += 1
        }
        return nil
    }

    /// One space between words, none around.
    private static func tidy(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
