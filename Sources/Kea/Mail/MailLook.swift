import SwiftUI

/// How Mail's surfaces are drawn, the Kea way: panes float on the window's glass, what sits inside a pane is a
/// soft raised box, and nothing is fenced in by a hard line. With a look that has no glass, panes are plain sheets.
struct MailPaneLook: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if theme.usesGlass {
            content
                .clipShape(shape)
                .glassBehind(.regular.tint(theme.ink.opacity(0.04)), in: shape)
                // A little light along the top edge, the way glass catches it.
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: [theme.ink.opacity(0.16), theme.ink.opacity(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
        } else {
            content
                .background(Color(nsColor: .textBackgroundColor), in: shape)
                .clipShape(shape)
                .overlay { shape.strokeBorder(theme.line, lineWidth: 0.5).allowsHitTesting(false) }
        }
    }
}

/// A box inside a pane: one mail, a file, a note, a field.
struct MailBox: ViewModifier {
    var radius: CGFloat = 12
    /// How much it stands out from the pane: 1 for a mail, more for small things on a mail.
    var lift: Double = 1
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.background(theme.ink.opacity(0.055 * lift), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// Something that floats over what scrolls under it: the reply bar.
struct MailFloat: ViewModifier {
    var radius: CGFloat = 16
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if theme.usesGlass {
            content
                .glassBehind(.regular, in: shape)
                .shadow(color: .black.opacity(0.2), radius: 18, y: 8)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(theme.ink.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
        }
    }
}

extension View {
    func mailPane() -> some View { modifier(MailPaneLook()) }
    func mailBox(radius: CGFloat = 12, lift: Double = 1) -> some View { modifier(MailBox(radius: radius, lift: lift)) }
    func mailFloat(radius: CGFloat = 16) -> some View { modifier(MailFloat(radius: radius)) }

    /// A field to type in: a soft box, with a ring in the accent colour while you type in it.
    func mailField(typing: Bool, radius: CGFloat = 9) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Color.primary.opacity(0.07), in: shape)
            .overlay { if typing { shape.strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1.5) } }
    }
}
