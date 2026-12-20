import SwiftUI

// Kea's logo. scripts/make-icon.sh draws the app icon from this file too.

/// Kea's bird: a round little parrot with a hooked beak, in mixed macaw blues (sky at the head, cobalt,
/// then deep navy at the tail), a teal-to-indigo wing and a warm gold underwing.
struct KeaMark: View {
    var mono: Color? = nil
    var blink = false

    static let feathers = [Color(red: 0.42, green: 0.82, blue: 1.0), Color(red: 0.12, green: 0.55, blue: 0.96),
                           Color(red: 0.13, green: 0.33, blue: 0.84), Color(red: 0.12, green: 0.18, blue: 0.52)]
    static let wingColors = [Color(red: 0.06, green: 0.70, blue: 0.78), Color(red: 0.13, green: 0.36, blue: 0.80), Color(red: 0.16, green: 0.17, blue: 0.55)]
    static let orange = [Color(red: 1.0, green: 0.84, blue: 0.22), Color(red: 1.0, green: 0.50, blue: 0.10)]
    static let beak = Color(red: 0.20, green: 0.21, blue: 0.25)

    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) / 100
            ctx.translateBy(x: (size.width - 100 * s) / 2, y: (size.height - 100 * s) / 2)
            ctx.scaleBy(x: s, y: s)
            func shade(_ colors: [Color], _ a: CGPoint, _ b: CGPoint) -> GraphicsContext.Shading {
                if let mono { return .color(mono) }
                return .linearGradient(Gradient(colors: colors), startPoint: a, endPoint: b)
            }
            ctx.fill(Self.body, with: shade(Self.feathers, CGPoint(x: 62, y: 12), CGPoint(x: 22, y: 94)))
            if mono == nil {
                // A soft light on the crown and chest, so the round body reads as round.
                ctx.fill(Self.body, with: .radialGradient(Gradient(colors: [.white.opacity(0.32), .white.opacity(0)]),
                                                         center: CGPoint(x: 58, y: 24), startRadius: 0, endRadius: 30))
            }
            ctx.fill(Self.underwing, with: shade(Self.orange, CGPoint(x: 30, y: 60), CGPoint(x: 66, y: 82)))
            ctx.fill(Self.wing, with: shade(Self.wingColors, CGPoint(x: 30, y: 50), CGPoint(x: 58, y: 78)))
            if let mono { ctx.fill(Self.beakPath, with: .color(mono.opacity(0.75))) }
            else { ctx.fill(Self.beakPath, with: .linearGradient(Gradient(colors: [Color(white: 0.48), Self.beak]), startPoint: CGPoint(x: 76, y: 30), endPoint: CGPoint(x: 92, y: 60))) }
            if mono == nil, !blink {
                // The pale ring round a macaw's eye.
                ctx.fill(Path(ellipseIn: CGRect(x: 56.5, y: 26.5, width: 17, height: 18)), with: .color(Color(red: 0.93, green: 0.97, blue: 1.0)))
            }
            let eye = blink ? Path(roundedRect: CGRect(x: 59.5, y: 34.5, width: 11, height: 2.8), cornerRadius: 1.4) : Path(ellipseIn: CGRect(x: 59.5, y: 29.5, width: 11, height: 12))
            ctx.fill(eye, with: .color(mono == nil ? Color(white: 0.08) : .black.opacity(0.0)))
            if mono != nil { ctx.blendMode = .destinationOut; ctx.fill(eye, with: .color(.black)); ctx.blendMode = .normal }
            if !blink, mono == nil {
                ctx.fill(Path(ellipseIn: CGRect(x: 64.6, y: 31.4, width: 4, height: 4)), with: .color(.white))
                ctx.fill(Path(ellipseIn: CGRect(x: 62.2, y: 37, width: 1.8, height: 1.8)), with: .color(.white.opacity(0.7)))
            }
        }
    }

    static var body: Path {
        var p = Path()
        p.move(to: CGPoint(x: 52, y: 12))
        p.addCurve(to: CGPoint(x: 78, y: 36), control1: CGPoint(x: 67, y: 12), control2: CGPoint(x: 78, y: 22))
        p.addCurve(to: CGPoint(x: 79, y: 52), control1: CGPoint(x: 78, y: 42), control2: CGPoint(x: 78, y: 47))
        p.addCurve(to: CGPoint(x: 70, y: 86), control1: CGPoint(x: 83, y: 64), control2: CGPoint(x: 80, y: 78))
        p.addCurve(to: CGPoint(x: 34, y: 91), control1: CGPoint(x: 61, y: 93), control2: CGPoint(x: 46, y: 95))
        p.addCurve(to: CGPoint(x: 12, y: 93), control1: CGPoint(x: 25, y: 88), control2: CGPoint(x: 18, y: 91))
        p.addCurve(to: CGPoint(x: 10, y: 86), control1: CGPoint(x: 7, y: 94.5), control2: CGPoint(x: 6, y: 90))
        p.addCurve(to: CGPoint(x: 21, y: 66), control1: CGPoint(x: 14, y: 81), control2: CGPoint(x: 19, y: 76))
        p.addCurve(to: CGPoint(x: 28, y: 32), control1: CGPoint(x: 21, y: 54), control2: CGPoint(x: 23, y: 42))
        p.addCurve(to: CGPoint(x: 52, y: 12), control1: CGPoint(x: 33, y: 20), control2: CGPoint(x: 41, y: 12))
        p.closeSubpath()
        return p
    }

    static var wing: Path {
        var p = Path()
        p.move(to: CGPoint(x: 28, y: 50))
        p.addCurve(to: CGPoint(x: 64, y: 66), control1: CGPoint(x: 42, y: 44), control2: CGPoint(x: 60, y: 50))
        p.addCurve(to: CGPoint(x: 30, y: 74), control1: CGPoint(x: 56, y: 76), control2: CGPoint(x: 40, y: 80))
        p.addCurve(to: CGPoint(x: 28, y: 50), control1: CGPoint(x: 24, y: 68), control2: CGPoint(x: 24, y: 58))
        p.closeSubpath()
        return p
    }

    static var underwing: Path {
        var p = Path()
        p.move(to: CGPoint(x: 26, y: 66))
        p.addCurve(to: CGPoint(x: 66, y: 64), control1: CGPoint(x: 34, y: 82), control2: CGPoint(x: 58, y: 84))
        p.addCurve(to: CGPoint(x: 26, y: 66), control1: CGPoint(x: 60, y: 90), control2: CGPoint(x: 30, y: 90))
        p.closeSubpath()
        return p
    }

    static var beakPath: Path {
        var p = Path()
        p.move(to: CGPoint(x: 72, y: 27))
        p.addCurve(to: CGPoint(x: 93, y: 50), control1: CGPoint(x: 84, y: 24), control2: CGPoint(x: 95, y: 34))
        p.addCurve(to: CGPoint(x: 87, y: 58), control1: CGPoint(x: 93, y: 55), control2: CGPoint(x: 90, y: 59))
        p.addCurve(to: CGPoint(x: 77, y: 46), control1: CGPoint(x: 86, y: 51), control2: CGPoint(x: 82, y: 47))
        p.addCurve(to: CGPoint(x: 72, y: 27), control1: CGPoint(x: 74, y: 40), control2: CGPoint(x: 71, y: 33))
        p.closeSubpath()
        return p
    }
}

/// The app icon: the bird on black, the same black as X (formerly Twitter).
struct KeaIcon: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack {
                Color.black
                KeaMark()
                    .frame(width: w * 0.84, height: w * 0.84)
                    .offset(x: -w * 0.025, y: w * 0.015)
                // A faint light along the top edge, so the shape still shows on a dark Dock.
                RoundedRectangle(cornerRadius: w * 0.2237, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: w * 0.008)
            }
            .clipShape(RoundedRectangle(cornerRadius: w * 0.2237, style: .continuous))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
