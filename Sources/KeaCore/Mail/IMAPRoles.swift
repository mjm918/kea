import Foundation

/// Works out what each mailbox is for: from the server's marks first, from well-known names second.
enum IMAPRoles {
    /// The role a server's mark stands for (SPECIAL-USE, and the older XLIST marks of Gmail).
    static func role(fromAttributes attributes: [String]) -> IMAPRole? {
        for attribute in attributes {
            switch attribute.lowercased() {
            case "\\inbox": return .inbox
            case "\\sent", "\\sentmail": return .sent
            case "\\drafts": return .drafts
            case "\\trash": return .trash
            case "\\junk", "\\spam": return .junk
            case "\\archive": return .archive
            case "\\all", "\\allmail": return .all
            case "\\flagged", "\\starred": return .flagged
            default: continue
            }
        }
        return nil
    }

    /// Gives every mailbox its role. Marks win. A name is only used for a role no mark has claimed.
    static func assign(_ mailboxes: [IMAPMailbox]) -> [IMAPMailbox] {
        var out = mailboxes
        var taken = Set<IMAPRole>()
        for index in out.indices {
            var role = role(fromAttributes: out[index].attributes) ?? .none
            if out[index].rawName.uppercased() == "INBOX" { role = .inbox }
            // Two mailboxes with one mark: the first keeps it.
            if role != .none, taken.contains(role) { role = .none }
            out[index].role = role
            if role != .none { taken.insert(role) }
        }
        for role in [IMAPRole.sent, .drafts, .trash, .junk, .archive, .all, .flagged] where !taken.contains(role) {
            guard let names = knownNames[role] else { continue }
            var best: (index: Int, depth: Int, rank: Int)?
            for index in out.indices where out[index].role == .none {
                guard let (leaf, depth) = leafForGuess(out[index]), let rank = names.firstIndex(of: leaf) else { continue }
                if best == nil || (depth, rank) < (best!.depth, best!.rank) { best = (index, depth, rank) }
            }
            if let best { out[best.index].role = role }
        }
        return out
    }

    /// The last piece of a name, in small letters, but only for mailboxes at the top or right under the inbox
    /// (or Gmail's own folder). `Work/Sent` is somebody's own folder, not the sent mail.
    private static func leafForGuess(_ mailbox: IMAPMailbox) -> (String, Int)? {
        let name = mailbox.name.lowercased().trimmingCharacters(in: .whitespaces)
        guard let delimiter = mailbox.delimiter, !delimiter.isEmpty else { return (name, 1) }
        let pieces = name.components(separatedBy: delimiter).filter { !$0.isEmpty }
        if pieces.count == 1 { return (pieces[0], 1) }
        if pieces.count == 2, ["inbox", "[gmail]", "[google mail]"].contains(pieces[0]) { return (pieces[1], 2) }
        return nil
    }

    /// Well-known names, the most usual first. Kept short on purpose: a wrong guess is worse than none.
    private static let knownNames: [IMAPRole: [String]] = [
        .sent: [
            "sent", "sent items", "sent mail", "sent messages", "sent-mail",
            "gesendet", "gesendete elemente", "gesendete objekte",
            "envoyés", "éléments envoyés", "messages envoyés",
            "enviados", "elementos enviados", "itens enviados",
            "inviata", "posta inviata", "verzonden", "verzonden items",
            "отправленные", "送信済み", "送信済みアイテム", "已发送", "已傳送", "寄件備份", "terkirim",
        ],
        .drafts: [
            "drafts", "draft", "entwürfe", "brouillons", "borradores", "borrador", "rascunhos",
            "bozze", "concepten", "черновики", "下書き", "草稿", "草稿箱", "draf",
        ],
        .trash: [
            "trash", "deleted items", "deleted messages", "deleted", "bin",
            "papierkorb", "gelöschte elemente", "gelöschte objekte",
            "corbeille", "éléments supprimés", "papelera", "elementos eliminados",
            "lixeira", "itens excluídos", "cestino", "posta eliminata",
            "prullenbak", "verwijderde items", "корзина", "удаленные",
            "ゴミ箱", "削除済みアイテム", "已删除", "已删除邮件", "垃圾桶", "sampah", "tong sampah",
        ],
        .junk: [
            "junk", "spam", "junk e-mail", "junk email", "junk mail", "bulk mail", "bulk",
            "junk-e-mail", "courrier indésirable", "indésirables", "pourriel", "correo no deseado",
            "lixo eletrônico", "lixo eletrónico", "posta indesiderata", "ongewenste e-mail", "ongewenst",
            "спам", "нежелательная почта", "迷惑メール", "垃圾邮件", "垃圾郵件",
        ],
        .archive: [
            "archive", "archives", "archiv", "archivo", "archivio", "arquivo", "archief",
            "архив", "アーカイブ", "归档", "封存", "arkib", "arsip",
        ],
        .all: ["all mail"],
        .flagged: ["starred", "flagged"],
    ]
}
