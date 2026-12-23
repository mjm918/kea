import SwiftUI

/// The Mail button in the top bar. With the sidebar open it sits at the far end of the sidebar's top; with the
/// sidebar shut it sits beside the sidebar's own button. One click opens Mail over the desk, the next goes back.
struct MailButton: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    let tint: Color
    private let mail = MailModel.shared

    var body: some View {
        // Ghost Mode keeps to its own tabs.
        if !browser.ghost, mail.enabled {
            let unread = mail.unread
            let on = browser.inMail
            Button { if on { browser.leaveMail() } else { browser.showMail() } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "envelope.fill").font(.system(size: 13, weight: .medium))
                    // A plain number. It stays while Mail is open, so the button keeps its width when clicked.
                    if unread > 0 {
                        Text(unread > 999 ? "999+" : "\(unread)").font(theme.font(-2, weight: .medium)).monospacedDigit()
                            .contentTransition(.numericText(value: Double(unread)))
                    }
                }
                .padding(.horizontal, unread > 0 ? 7 : 0)
                .frame(minWidth: 26, minHeight: 26)
                // The number counts up with a small spring.
                .animation(.spring(response: 0.3, dampingFraction: 0.62), value: unread)
            }
            .buttonStyle(MailButtonStyle(tint: tint, on: on))
            .help(on ? "Back to your tabs (⌘W)" : (unread > 0 ? "Mail: \(unread) unread" : "Mail"))
            .accessibilityLabel(unread > 0 ? "Mail, \(unread) unread" : "Mail")
            .accessibilityAddTraits(on ? .isSelected : [])
            .anchorPreference(key: MailButtonPlace.self, value: .bounds) { $0 }
            .noWindowDrag()
        }
    }
}

/// Where the Mail button is, so a note about new mail can drop from it.
struct MailButtonPlace: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// Like the other icon buttons of the top bar, but wide enough for a number, and filled while Mail is open.
private struct MailButtonStyle: ButtonStyle {
    let tint: Color
    let on: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(tint)
            .background(tint.opacity(configuration.isPressed ? 0.2 : (on ? 0.14 : (hovering ? 0.1 : 0))),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
