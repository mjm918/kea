import Foundation

/// The charsets mail names and the two mail transfer encodings, read with a forgiving hand:
/// broken input gives the best text it can, never an error.
public enum MIMECoding: Sendable {
    // MARK: Charsets

    /// The text encoding for a charset name as mail writes it ("utf-8", "ISO-8859-2", "gb2312"…). Nil when unknown.
    public static func encoding(named name: String) -> String.Encoding? {
        let key = name.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'")).lowercased()
        switch key {
        case "":
            return nil
        case "utf-8", "utf8", "unicode-1-1-utf-8":
            return .utf8
        case "us-ascii", "ascii", "ansi_x3.4-1968", "iso646-us":
            return .ascii
        // Mail that says Latin-1 very often holds Windows-1252 bytes (curly quotes, the euro sign).
        case "iso-8859-1", "iso8859-1", "iso_8859-1", "latin1", "l1", "windows-1252", "cp1252", "x-cp1252":
            return .windowsCP1252
        // The newer Chinese set reads the two older ones too.
        case "gb2312", "gbk", "x-gbk", "cp936", "gb18030", "gb_2312-80":
            return fromCF(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        case "ks_c_5601-1987", "ks_c_5601-1989", "ksc5601", "cp949", "x-windows-949":
            return fromCF(CFStringEncoding(CFStringEncodings.dosKorean.rawValue))
        default:
            let cf = CFStringConvertIANACharSetNameToEncoding(key as CFString)
            return cf == kCFStringEncodingInvalidId ? nil : fromCF(cf)
        }
    }

    private static func fromCF(_ cf: CFStringEncoding) -> String.Encoding? {
        let ns = CFStringConvertEncodingToNSStringEncoding(cf)
        return ns == UInt(kCFStringEncodingInvalidId) ? nil : String.Encoding(rawValue: ns)
    }

    /// Text from bytes in the named charset. A wrong or missing name falls back to UTF-8, then Windows-1252.
    public static func string(_ data: Data, charset: String?) -> String {
        var data = data
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = Data(data.dropFirst(3)) }
        if let charset, let encoding = encoding(named: charset) {
            if encoding == .utf8 { return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self) }
            if encoding == .windowsCP1252, let text = utf8IfClearlySo(data) { return text }
            if encoding != .ascii, let text = String(data: data, encoding: encoding) { return text }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
    }

    /// Mail labelled Latin-1 that is really UTF-8: valid UTF-8 with letters beyond ASCII hardly ever happens by chance.
    private static func utf8IfClearlySo(_ data: Data) -> String? {
        guard data.contains(where: { $0 >= 0xC2 }), let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    // MARK: Reading

    /// The bytes behind a transfer encoding name ("base64", "quoted-printable"; anything else is taken as it is).
    public static func decode(_ data: Data, transferEncoding: String) -> Data {
        switch transferEncoding.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "base64": return base64(data)
        case "quoted-printable": return quotedPrintable(data)
        default: return data
        }
    }

    /// Base64 with line breaks, stray characters, missing padding and several padded blocks in a row all allowed.
    public static func base64(_ data: Data) -> Data {
        // The system decoder is fast, but it stops at the first padding and drops the web-safe letters,
        // so it is used only for text with neither in the wrong place.
        let plain = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            var padded = false
            for byte in bytes {
                if byte == 61 {
                    padded = true
                } else if byte == 45 || byte == 95 || (padded && byte > 32) {
                    return false
                }
            }
            return true
        }
        if plain, let clean = Data(base64Encoded: data, options: .ignoreUnknownCharacters) { return clean }
        var out = Data(capacity: data.count * 3 / 4)
        var bits: UInt32 = 0
        var count = 0
        // What is left of a block that ended early: two letters hold one byte, three hold two.
        func tail() {
            if count == 2 {
                out.append(UInt8((bits >> 4) & 0xFF))
            } else if count == 3 {
                out.append(UInt8((bits >> 10) & 0xFF))
                out.append(UInt8((bits >> 2) & 0xFF))
            }
            bits = 0
            count = 0
        }
        for byte in [UInt8](data) {
            let value: UInt32
            switch byte {
            case 65...90: value = UInt32(byte) - 65
            case 97...122: value = UInt32(byte) - 97 + 26
            case 48...57: value = UInt32(byte) - 48 + 52
            case 43, 45: value = 62
            case 47, 95: value = 63
            case 61:
                tail()
                continue
            default:
                continue
            }
            bits = (bits << 6) | value
            count += 1
            if count == 4 {
                out.append(UInt8((bits >> 16) & 0xFF))
                out.append(UInt8((bits >> 8) & 0xFF))
                out.append(UInt8(bits & 0xFF))
                bits = 0
                count = 0
            }
        }
        tail()
        return out
    }

    /// Quoted-printable: "=XX" is a byte, "=" at the end of a line joins it to the next. A stray "=" stays as it is.
    public static func quotedPrintable(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        // Spaces typed at the end of a line were added on the way and go; an encoded "=20" there stays.
        var looseSpaces = 0
        var i = 0
        while i < bytes.count {
            let byte = bytes[i]
            if byte == 61 {
                if i + 2 < bytes.count, let high = hex(bytes[i + 1]), let low = hex(bytes[i + 2]) {
                    out.append(high << 4 | low)
                    looseSpaces = 0
                    i += 3
                    continue
                }
                var j = i + 1
                while j < bytes.count, bytes[j] == 32 || bytes[j] == 9 { j += 1 }
                if j < bytes.count, bytes[j] == 10 { i = j + 1; continue }
                if j + 1 < bytes.count, bytes[j] == 13, bytes[j + 1] == 10 { i = j + 2; continue }
                if j == bytes.count { break }
                out.append(byte)
                looseSpaces = 0
                i += 1
                continue
            }
            if byte == 10 || (byte == 13 && i + 1 < bytes.count && bytes[i + 1] == 10) {
                if looseSpaces > 0 { out.removeLast(looseSpaces) }
                looseSpaces = 0
            } else if byte == 32 || byte == 9 {
                looseSpaces += 1
            } else if byte != 13 {
                looseSpaces = 0
            }
            out.append(byte)
            i += 1
        }
        return Data(out)
    }

    static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48
        case 65...70: return byte - 55
        case 97...102: return byte - 87
        default: return nil
        }
    }

    // MARK: Writing

    /// Base64 in lines of 76, each ended by CRLF but the last.
    static func base64Lines(_ data: Data) -> String {
        data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
    }

    /// Quoted-printable for text whose line breaks are already CRLF. No line is longer than 76.
    static func quotedPrintable(encoding data: Data) -> String {
        let bytes = [UInt8](data)
        let digits = Array("0123456789ABCDEF".utf8)
        let from = Array("From ".utf8)
        func coded(_ byte: UInt8) -> [UInt8] { [61, digits[Int(byte >> 4)], digits[Int(byte & 15)]] }
        var out = [UInt8]()
        out.reserveCapacity(bytes.count + bytes.count / 8)
        var line = [UInt8]()

        // A space or tab may not end a line: the last one is written as its code.
        func closeLine(hard: Bool) {
            if let last = line.last, last == 32 || last == 9 {
                line.removeLast()
                if line.count + 3 > 76 {
                    out += line
                    out += [61, 13, 10]
                    line = []
                }
                line += coded(last)
            }
            out += line
            if hard { out += [13, 10] }
            line = []
        }

        var i = 0
        while i < bytes.count {
            let byte = bytes[i]
            if byte == 13, i + 1 < bytes.count, bytes[i + 1] == 10 {
                closeLine(hard: true)
                i += 2
                continue
            }
            if byte == 10 || byte == 13 {
                closeLine(hard: true)
                i += 1
                continue
            }
            // At the start of a line a "." and the word "From " are coded, so no server on the way mistakes them.
            func piece(atStart: Bool) -> [UInt8] {
                if byte == 61 || byte > 126 || (byte < 32 && byte != 9) { return coded(byte) }
                if atStart, byte == 46 { return coded(byte) }
                if atStart, byte == 70, bytes[i...].starts(with: from) { return coded(byte) }
                return [byte]
            }
            var next = piece(atStart: line.isEmpty)
            if line.count + next.count > 75 {
                out += line
                out += [61, 13, 10]
                line = []
                next = piece(atStart: true)
            }
            line += next
            i += 1
        }
        if !line.isEmpty { closeLine(hard: false) }
        return String(decoding: out, as: UTF8.self)
    }
}
