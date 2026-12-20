import Foundation

/// A set of colours pulled from a page or a picture, with ways to take them into other apps.
public struct Palette: Equatable, Sendable {
    public struct Swatch: Equatable, Sendable, Identifiable {
        public var id: String { color.hex }
        public var color: RGB
        /// How much of the page it covers, 0 to 1.
        public var share: Double
        /// Where it came from on the page: "Background", "Text", "Buttons", … Empty when from pixels only.
        public var role: String

        public init(color: RGB, share: Double, role: String = "") {
            self.color = color; self.share = share; self.role = role
        }
    }

    public var name: String
    public var swatches: [Swatch]

    public init(name: String, swatches: [Swatch]) {
        self.name = name; self.swatches = swatches
    }

    // MARK: Pulling colours from pixels

    /// The main colours of a picture, biggest first. `pixels` is RGBA, 8 bits each. Close colours are
    /// merged, so a gradient counts as one colour and not twenty.
    public static func extract(rgba pixels: [UInt8], count: Int = 8) -> [Swatch] {
        // Count colours in a coarse grid (5 bits a channel), keeping the true average of each cell.
        var cells: [Int: (r: Double, g: Double, b: Double, n: Double)] = [:]
        var total = 0.0
        var i = 0
        while i + 3 < pixels.count {
            if pixels[i + 3] > 200 {
                let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                let key = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
                var cell = cells[key] ?? (0, 0, 0, 0)
                cell.r += Double(r); cell.g += Double(g); cell.b += Double(b); cell.n += 1
                cells[key] = cell
                total += 1
            }
            i += 4
        }
        guard total > 0 else { return [] }
        var groups: [(color: RGB, n: Double)] = cells.values
            .map { (RGB(r: $0.r / $0.n / 255, g: $0.g / $0.n / 255, b: $0.b / $0.n / 255), $0.n) }
            .sorted { $0.1 > $1.1 }
        // Fold each colour into a bigger one that looks nearly the same.
        var merged: [(color: RGB, n: Double)] = []
        for group in groups {
            if let j = merged.firstIndex(where: { $0.color.distance(to: group.color) < 0.12 }) {
                let a = merged[j], w = a.n + group.n
                merged[j] = (RGB(r: (a.color.r * a.n + group.color.r * group.n) / w,
                                 g: (a.color.g * a.n + group.color.g * group.n) / w,
                                 b: (a.color.b * a.n + group.color.b * group.n) / w), w)
            } else {
                merged.append(group)
            }
        }
        groups = merged.sorted { $0.n > $1.n }
        // Keep colours that cover at least a little of the picture.
        return groups.prefix(count).filter { $0.n / total >= 0.004 }.map { Swatch(color: $0.color, share: $0.n / total) }
    }

    // MARK: Taking colours elsewhere

    /// CSS custom properties: --color-1: #1C3A46; …
    public var css: String {
        var lines = [":root {"]
        for (i, swatch) in swatches.enumerated() {
            let name = swatch.role.isEmpty ? "color-\(i + 1)" : Self.slug(swatch.role)
            lines.append("  --\(name): \(swatch.color.hex);")
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    /// Adobe Swatch Exchange (.ase), for Illustrator, Photoshop, Affinity and others.
    public var ase: Data {
        var data = Data("ASEF".utf8)
        data.appendBE(UInt16(1)); data.appendBE(UInt16(0))
        data.appendBE(UInt32(swatches.count))
        for (i, swatch) in swatches.enumerated() {
            let name = swatch.role.isEmpty ? swatch.color.hex : "\(swatch.role) \(swatch.color.hex)"
            let utf16 = Array(name.utf16) + [0]
            var block = Data()
            block.appendBE(UInt16(utf16.count))
            for unit in utf16 { block.appendBE(unit) }
            block.append(Data("RGB ".utf8))
            block.appendBE(Float32(swatch.color.r).bitPattern)
            block.appendBE(Float32(swatch.color.g).bitPattern)
            block.appendBE(Float32(swatch.color.b).bitPattern)
            block.appendBE(UInt16(2))  // a normal colour
            data.appendBE(UInt16(0x0001))
            data.appendBE(UInt32(block.count))
            data.append(block)
            _ = i
        }
        return data
    }

    /// Procreate's .swatches file: a zip holding Swatches.json, with colours as hue, saturation, brightness.
    public var procreate: Data {
        let colours: [[String: Any]] = swatches.prefix(30).map { swatch in
            let hsb = swatch.color.hsb
            return ["hue": hsb.h, "saturation": hsb.s, "brightness": hsb.b, "alpha": 1, "colorSpace": 0]
        }
        let json: [[String: Any]] = [["name": name, "swatches": colours]]
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("[]".utf8)
        return Zip.stored(files: [("Swatches.json", body)])
    }

    static func slug(_ text: String) -> String {
        let lowered = text.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return String(lowered).split(separator: "-").joined(separator: "-")
    }
}

extension RGB {
    /// How far apart two colours look, roughly: 0 the same, about 1.7 black to white.
    public func distance(to other: RGB) -> Double {
        // Weighted for the eye: green matters most, blue least.
        let mean = (r + other.r) / 2
        let dr = r - other.r, dg = g - other.g, db = b - other.b
        return ((2 + mean) * dr * dr + 4 * dg * dg + (3 - mean) * db * db).squareRoot() / 3
    }

    /// Hue, saturation and brightness, each 0 to 1.
    public var hsb: (h: Double, s: Double, b: Double) {
        let maxV = max(r, g, b), minV = min(r, g, b), delta = maxV - minV
        var h = 0.0
        if delta > 0 {
            if maxV == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxV == g { h = (b - r) / delta + 2 }
            else { h = (r - g) / delta + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, maxV == 0 ? 0 : delta / maxV, maxV)
    }
}

/// A zip file with its files stored as they are (no squeezing): enough for small exports.
public enum Zip {
    public static func stored(files: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var central = Data()
        for file in files {
            let name = Data(file.name.utf8)
            let crc = CRC32.checksum(file.data)
            let offset = UInt32(out.count)
            out.appendLE(UInt32(0x04034B50)); out.appendLE(UInt16(20)); out.appendLE(UInt16(0)); out.appendLE(UInt16(0))
            out.appendLE(UInt16(0)); out.appendLE(UInt16(0x21))  // time and date: 1980-01-01
            out.appendLE(crc); out.appendLE(UInt32(file.data.count)); out.appendLE(UInt32(file.data.count))
            out.appendLE(UInt16(name.count)); out.appendLE(UInt16(0))
            out.append(name); out.append(file.data)

            central.appendLE(UInt32(0x02014B50)); central.appendLE(UInt16(20)); central.appendLE(UInt16(20))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0x21))
            central.appendLE(crc); central.appendLE(UInt32(file.data.count)); central.appendLE(UInt32(file.data.count))
            central.appendLE(UInt16(name.count)); central.appendLE(UInt16(0)); central.appendLE(UInt16(0))
            central.appendLE(UInt16(0)); central.appendLE(UInt16(0)); central.appendLE(UInt32(0)); central.appendLE(offset)
            central.append(name)
        }
        let start = UInt32(out.count)
        out.append(central)
        out.appendLE(UInt32(0x06054B50)); out.appendLE(UInt16(0)); out.appendLE(UInt16(0))
        out.appendLE(UInt16(files.count)); out.appendLE(UInt16(files.count))
        out.appendLE(UInt32(central.count)); out.appendLE(start); out.appendLE(UInt16(0))
        return out
    }
}

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFFFFFF
    }
}

extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) { Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) } }
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
