import KeaCore
import SwiftUI

/// New mail while Kea is in front: a small card that drops from the Mail button and leaves by itself.
/// The pointer over it holds it, and a click on a mail opens it.
struct MailNoticeCard: View {
    @Environment(\.theme) private var theme
    private let board = MailNoticeBoard.shared
    private let mail = MailModel.shared
    static let width: CGFloat = 310

    var body: some View {
        let rows = board.card
        let shown = Array(rows.prefix(3))
        let more = rows.count - shown.count
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(shown) { row in
                    MailNoticeRow(row: row, full: rows.count == 1)
                }
            }
            if more > 0 {
                Text("and \(more) more").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 8)
            }
            HStack(spacing: 6) {
                if rows.count == 1, let row = rows.first {
                    Button("Archive") { mail.archive(mail: row, quietly: false); MailNotices.closeCard() }
                }
                Button("Mark as Read") { mail.setRead(true, mails: rows); MailNotices.closeCard() }
                Spacer(minLength: 0)
                if rows.count > 1 {
                    Button("Open Mail") { MailNotices.clicked(0) }
                }
            }
            .buttonStyle(MailBarStyle())
            .padding(.horizontal, 6)
        }
        .padding(8)
        .frame(width: Self.width, alignment: .leading)
        .mailFloat(radius: 14)
        .onHover { board.held = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New mail")
    }
}

private struct MailNoticeRow: View {
    let row: MailRow
    /// The only mail on the card: its first lines show too.
    let full: Bool
    @State private var hovering = false

    var body: some View {
        Button { MailNotices.clicked(row.id) } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.from.shown).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(MailFormat.short(row.date)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(row.code.isEmpty ? (row.subject.isEmpty ? "(no subject)" : row.subject) : "Sign-in code \(row.code)")
                    .font(.system(size: 13)).foregroundStyle(.primary).lineLimit(1)
                if full, !row.snippet.isEmpty {
                    Text(row.snippet).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open this mail")
    }
}

/// Puts the card under the Mail button of the window in front.
struct MailNoticeLayer: View {
    @Environment(\.browser) private var browser
    let place: Anchor<CGRect>?
    private let board = MailNoticeBoard.shared
    private let app = AppModel.shared

    var body: some View {
        GeometryReader { geo in
            if let place, !board.card.isEmpty, browser === app.browser {
                let button = geo[place]
                // Centred under the button, and never past the window's edge.
                let x = min(max(button.midX - MailNoticeCard.width / 2, 10), max(10, geo.size.width - MailNoticeCard.width - 10))
                MailNoticeCard()
                    .offset(x: x, y: button.maxY + 6)
                    .transition(.asymmetric(insertion: .scale(scale: 0.85, anchor: UnitPoint(x: (button.midX - x) / MailNoticeCard.width, y: 0)).combined(with: .opacity).combined(with: .offset(y: -8)),
                                            removal: .opacity.combined(with: .offset(y: -6))))
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.78), value: board.card.isEmpty)
        .animation(.easeOut(duration: 0.18), value: board.card.count)
    }
}
