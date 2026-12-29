import KeaCore
import SwiftUI

/// How far Kea is with asking a mailing list to stop. Kept until Kea quits.
enum MailLeave: Equatable {
    case asking, asked, failed(String)

    /// The same for every mail of one sender to one account.
    static func key(_ message: MailRow) -> String { message.account + " " + message.from.address.lowercased() }
}

/// Under a mail from a list: the way out, and after a click what came of it.
struct MailLeaveRow: View {
    let unsubscribe: MailUnsubscribe
    let message: MailRow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let mail = MailModel.shared

    var body: some View {
        let state = mail.leaving[MailLeave.key(message)]
        HStack(spacing: 6) {
            switch state {
            case nil:
                words("This is a mailing list.")
                button("Unsubscribe", unsubscribe.oneClick ? "Kea tells the list to stop, without opening its page." : "Opens the list’s own page to stop its mail.") {
                    MailActions.unsubscribe(unsubscribe, message: message)
                }
            case .asking:
                ProgressView().controlSize(.small)
                words("Asking the list to stop…")
            case .asked:
                Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                words("Asked \(message.from.shown) to stop. It can take a few days.")
            case .failed(let why):
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                words(why + " Its own page may still work.")
                if let link = unsubscribe.links.first {
                    button("Open Its Page", "Opens the list’s own page to stop its mail.") { MailLinkOpener.open(link, account: message.account) }
                }
                button("Try Again", "Asks the list once more.") { MailActions.unsubscribe(unsubscribe, message: message) }
            }
        }
        // The same height in every state: the mail below must not move.
        .frame(minHeight: 22)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: state)
    }

    private func words(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ title: String, _ help: String, _ act: @escaping () -> Void) -> some View {
        Button(title, action: act).buttonStyle(BarButtonStyle(small: true)).fixedSize().help(help)
    }
}
