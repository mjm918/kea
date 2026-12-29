// Draws the two parts of Kea's app icon: the bird (Sources/Kea/UI/KeaMark.swift) and the glass behind it.
// Run scripts/make-icon.sh.
import AppKit
import SwiftUI

func rgb(_ v: UInt32) -> Color { Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255) }

let side = 1024.0

struct Bird: View {
    var body: some View {
        KeaMark()
            .frame(width: side * 0.84, height: side * 0.84)
            .offset(x: -side * 0.025, y: side * 0.015)
            .frame(width: side, height: side)
    }
}

/// Kea's window glass: a desktop picture seen through it, blurred, with smoke (dark) or milk (light) over it.
/// The Mac does not let a stored icon be see-through (it puts such a one in a box), so what is behind is painted.
struct Glass: View {
    let dark: Bool

    private func patch(_ dark: UInt32, _ light: UInt32, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ angle: Double) -> some View {
        Ellipse().fill(rgb(self.dark ? dark : light)).frame(width: w, height: h).rotationEffect(.degrees(angle)).position(x: x, y: y)
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: dark ? [rgb(0xA9BCE6), rgb(0x55689F)] : [rgb(0xCFE0F7), rgb(0x9DB4DC)], startPoint: .topTrailing, endPoint: .bottomLeading)
            ZStack {
                patch(0xF2A7A0, 0xFFD9CC, 900, 130, 760, 380, 24)
                patch(0x7FC4DC, 0xBDE6F2, 90, 250, 760, 420, -34)
                patch(0x5A6BB8, 0x9FB3EA, 420, 720, 1100, 330, -20)
                patch(0x8E5BA6, 0xE0CDF2, 880, 860, 720, 420, -22)
            }
            .blur(radius: 130)
            dark ? rgb(0x101418).opacity(0.44) : Color.white.opacity(0.42)
            LinearGradient(colors: [.white.opacity(dark ? 0.10 : 0.30), .white.opacity(0)], startPoint: .top, endPoint: .center)
        }
        .frame(width: side, height: side)
        .clipped()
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
    guard let image = renderer.cgImage, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { fatalError("could not draw \(path)") }
    try! png.write(to: URL(fileURLWithPath: path))
}

MainActor.assumeIsolated {
    let args = CommandLine.arguments
    if args[1] == "parts" {
        draw(Bird(), to: args[2] + "/bird.png")
        draw(Glass(dark: true), to: args[2] + "/glass-dark.png")
        draw(Glass(dark: false), to: args[2] + "/glass-light.png")
    } else {
        draw(Framed(picture: NSImage(contentsOfFile: args[2])!, size: 256), to: args[3])
    }
}
