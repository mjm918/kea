// Draws Kea's app icon from KeaIcon in Sources/Kea/UI/KeaMark.swift. Run scripts/make-icon.sh.
import SwiftUI
import AppKit

@MainActor func render(_ size: CGFloat, to path: String) {
    // macOS icon grid: the shape fills 824 of 1024, with room for its shadow.
    let view = ZStack {
        KeaIcon()
            .frame(width: size * 824 / 1024, height: size * 824 / 1024)
            .shadow(color: .black.opacity(0.28), radius: size * 10 / 1024, y: size * 10 / 1024)
    }
    .frame(width: size, height: size)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 1
    guard let image = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { fatalError("could not draw \(size)") }
    try! png.write(to: URL(fileURLWithPath: path))
}

MainActor.assumeIsolated {
    let dir = CommandLine.arguments[1]
    for (name, size) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                         ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
        render(CGFloat(size), to: "\(dir)/icon_\(name).png")
    }
}
