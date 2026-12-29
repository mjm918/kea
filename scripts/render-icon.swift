// Draws the two parts of Kea's app icon: the bird (Sources/Kea/UI/KeaMark.swift) and the glass behind it.
// Run scripts/make-icon.sh.
import AppKit
import CoreImage
import SwiftUI

let side = 1024.0

struct Bird: View {
    var body: some View {
        KeaMark()
            .frame(width: side * 0.84, height: side * 0.84)
            .offset(x: -side * 0.025, y: side * 0.015)
            .frame(width: side, height: side)
    }
}

/// Three sheets of glass behind the bird, like open tabs: gold and teal, the colours of its wing, and a clear one on
/// top. Each shows what lies behind it, blurred.
/// The Mac does not let a stored icon be see-through (it puts such a one in a box), so the glass is painted.
enum Sheets {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static let context = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])
    static let whole = CGRect(x: 0, y: 0, width: side, height: side)

    static func colour(_ v: UInt32, _ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: alpha)
    }

    /// The picture so far with more drawn on it, the zero point at the top left.
    static func paint(on picture: CGImage?, _ draw: (CGContext) -> Void) -> CGImage {
        let c = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        if let picture { c.draw(picture, in: whole) }
        c.translateBy(x: 0, y: side); c.scaleBy(x: 1, y: -1)
        draw(c)
        return c.makeImage()!
    }

    static func blurred(_ picture: CGImage, _ radius: Double) -> CGImage {
        let image = CIImage(cgImage: picture)
        return context.createCGImage(image.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: image.extent), from: image.extent, format: .RGBA8, colorSpace: space)!
    }

    static func fall(_ c: CGContext, _ from: CGColor, _ to: CGColor, _ top: Double, _ bottom: Double) {
        let gradient = CGGradient(colorsSpace: space, colors: [from, to] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(gradient, start: CGPoint(x: side / 2, y: top), end: CGPoint(x: side / 2, y: bottom), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    static func picture(dark: Bool) -> CGImage {
        var picture = paint(on: nil) { fall($0, colour(dark ? 0x232B3A : 0xE9F1FA), colour(dark ? 0x0D1119 : 0xB7CBE4), 0, side) }
        // Turn, place, colour in the dark and in the light look, how much of that colour covers what is behind.
        let sheets: [(turn: Double, x: Double, y: Double, dark: UInt32, light: UInt32, cover: Double)] = [
            (-19, -30, 22, 0xFF9D2E, 0xFFC04D, dark ? 0.86 : 0.88),
            (-6, 2, 4, 0x12B5C4, 0x5FD6E4, dark ? 0.86 : 0.88),
            (7, 34, -12, 0x39455B, 0xFFFFFF, dark ? 0.86 : 0.74),
        ]
        for sheet in sheets {
            var place = CGAffineTransform(translationX: side / 2 + sheet.x, y: side / 2 + sheet.y).rotated(by: sheet.turn * .pi / 180)
            let shape = CGPath(roundedRect: CGRect(x: -372, y: -372, width: 744, height: 744), cornerWidth: 168, cornerHeight: 168, transform: nil).copy(using: &place)!
            let behind = blurred(picture, 26)
            picture = paint(on: picture) { c in
                c.saveGState()
                c.setShadow(offset: CGSize(width: 0, height: 14), blur: 50, color: colour(0, dark ? 0.55 : 0.20))
                c.addPath(shape); c.setFillColor(colour(dark ? 0x1B2230 : 0xDDE8F5)); c.fillPath()
                c.restoreGState()
                c.addPath(shape); c.clip()
                c.saveGState()
                c.translateBy(x: 0, y: side); c.scaleBy(x: 1, y: -1); c.draw(behind, in: whole)
                c.restoreGState()
                c.setFillColor(colour(dark ? sheet.dark : sheet.light, sheet.cover)); c.fill(whole)
                fall(c, colour(0xFFFFFF, dark ? 0.16 : 0.42), colour(0xFFFFFF, 0), 120, 860)
                // The bright edge. Half of it is outside, and cut off.
                c.addPath(shape); c.setStrokeColor(colour(0xFFFFFF, dark ? 0.42 : 0.95)); c.setLineWidth(9); c.strokePath()
            }
        }
        return picture
    }
}

/// The finished icon with room and a shadow round it, for the README.
struct Framed: View {
    let picture: NSImage
    let size: CGFloat

    var body: some View {
        Image(nsImage: picture).resizable().interpolation(.high)
            .frame(width: size * 824 / 1024, height: size * 824 / 1024)
            .shadow(color: .black.opacity(0.28), radius: size * 10 / 1024, y: size * 10 / 1024)
            .frame(width: size, height: size)
    }
}

@MainActor func draw(_ view: some View, to path: String) {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 1
    guard let image = renderer.cgImage else { fatalError("could not draw \(path)") }
    write(image, to: path)
}

func write(_ image: CGImage, to path: String) {
    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { fatalError("could not write \(path)") }
    try! png.write(to: URL(fileURLWithPath: path))
}

MainActor.assumeIsolated {
    let args = CommandLine.arguments
    if args[1] == "parts" {
        draw(Bird(), to: args[2] + "/bird.png")
        write(Sheets.picture(dark: true), to: args[2] + "/glass-dark.png")
        write(Sheets.picture(dark: false), to: args[2] + "/glass-light.png")
    } else {
        draw(Framed(picture: NSImage(contentsOfFile: args[2])!, size: 256), to: args[3])
    }
}
