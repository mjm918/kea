import Foundation

/// Mailbox names on the wire: IMAP's own "modified UTF-7", where `Entwürfe` travels as `Entw&APw-rfe`.
public enum IMAPUTF7 {
    /// The readable name. Nil when the text is not well-formed modified UTF-7.
    public static func decode(_ text: String) -> String? {
        let bytes = Array(text.utf8)
        var units: [UInt16] = []
        var index = 0
        while index < bytes.count {
            let b = bytes[index]
            guard b == 0x26 else { // not &
                guard b < 0x80 else { return nil }
                units.append(UInt16(b))
                index += 1
                continue
            }
            guard let dash = bytes[(index + 1)...].firstIndex(of: 0x2D) else { return nil }
            let inner = bytes[(index + 1)..<dash]
            index = dash + 1
            if inner.isEmpty { units.append(0x26); continue }
            var base64 = String(decoding: inner, as: UTF8.self).replacingOccurrences(of: ",", with: "/")
            guard !base64.contains("=") else { return nil }
            while base64.count % 4 != 0 { base64.append("=") }
            guard let data = Data(base64Encoded: base64), !data.isEmpty, data.count % 2 == 0 else { return nil }
            let raw = [UInt8](data)
            for pair in stride(from: 0, to: raw.count, by: 2) {
                units.append(UInt16(raw[pair]) << 8 | UInt16(raw[pair + 1]))
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// The name as it must be sent to a server.
    public static func encode(_ text: String) -> String {
        var out = ""
        var waiting: [UInt16] = []

        func flush() {
            guard !waiting.isEmpty else { return }
            var data = Data(capacity: waiting.count * 2)
            for unit in waiting {
                data.append(UInt8(unit >> 8))
                data.append(UInt8(unit & 0xFF))
            }
            let base64 = data.base64EncodedString()
                .replacingOccurrences(of: "/", with: ",")
                .replacingOccurrences(of: "=", with: "")
            out += "&" + base64 + "-"
            waiting = []
        }

        for scalar in text.unicodeScalars {
            if scalar.value >= 0x20, scalar.value <= 0x7E {
                flush()
                if scalar == "&" { out += "&-" } else { out.unicodeScalars.append(scalar) }
            } else {
                waiting.append(contentsOf: String(scalar).utf16)
            }
        }
        flush()
        return out
    }

    /// A name from a server made readable: plain UTF-8 is kept, modified UTF-7 is decoded, anything odd stays as it is.
    public static func readable(_ raw: String) -> String {
        if raw.unicodeScalars.contains(where: { !$0.isASCII }) { return raw }
        guard raw.contains("&") else { return raw }
        return decode(raw) ?? raw
    }
}
