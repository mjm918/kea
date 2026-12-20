import Foundation
import Testing
@testable import KeaCore

@Suite struct PaletteTests {
    /// A picture: 70% dark navy, 25% near-white, 5% orange, plus a slightly different navy that should merge.
    private func picture() -> [UInt8] {
        var pixels: [UInt8] = []
        func add(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ n: Int) { for _ in 0..<n { pixels += [r, g, b, 255] } }
        add(16, 20, 24, 600)
        add(18, 22, 27, 100)
        add(240, 240, 238, 250)
        add(255, 107, 44, 50)
        return pixels
    }

    @Test func extractsMainColoursBiggestFirst() {
        let swatches = Palette.extract(rgba: picture())
        #expect(swatches.count == 3)
        #expect(swatches[0].color.distance(to: RGB(css: "#101418")!) < 0.03)
        #expect(abs(swatches[0].share - 0.7) < 0.01)
        #expect(swatches[2].color.distance(to: RGB(css: "#FF6B2C")!) < 0.03)
    }

    @Test func exports() throws {
        let palette = Palette(name: "Night Press", swatches: [
            .init(color: RGB(css: "#101418")!, share: 0.7, role: "Background"),
            .init(color: RGB(css: "#FF6B2C")!, share: 0.05, role: "Buttons"),
        ])
        #expect(palette.css == ":root {\n  --background: #101418;\n  --buttons: #FF6B2C;\n}")

        let ase = palette.ase
        #expect(ase.prefix(4) == Data("ASEF".utf8))
        #expect(ase[8...11] == Data([0, 0, 0, 2]))

        let zip = palette.procreate
        #expect(zip.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
        #expect(String(decoding: zip, as: UTF8.self).contains("Swatches.json"))
        // The zip opens with the system's own tool.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kea-zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("p.swatches")
        try zip.write(to: file)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-tq", file.path]
        unzip.standardOutput = FileHandle.nullDevice
        try unzip.run(); unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
    }

    @Test func hsb() {
        let orange = RGB(css: "#FF8000")!.hsb
        #expect(abs(orange.h - 30.0 / 360) < 0.01)
        #expect(abs(orange.s - 1) < 0.001 && abs(orange.b - 1) < 0.001)
    }
}

@Suite struct FontMatchTests {
    @Test func freeAndClose() {
        #expect(FontMatch.lookup("Inter").isFree)
        #expect(FontMatch.lookup("\"Inter Variable\"").isFree)
        let proxima = FontMatch.lookup("proxima-nova".replacingOccurrences(of: "-", with: " "))
        #expect(!proxima.isFree)
        #expect(proxima.alternatives.first == "Figtree")
        #expect(FontMatch.lookup("Avenir Next LT Pro").alternatives.first == "Nunito Sans")
        let sf = FontMatch.lookup("-apple-system")
        #expect(!sf.isFree && sf.alternatives == ["Inter"] && sf.note != nil)
        #expect(FontMatch.lookup("Some Studio Font").alternatives.isEmpty)
    }
}
