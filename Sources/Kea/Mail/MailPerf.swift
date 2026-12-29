import AppKit
import KeaCore
import QuartzCore

/// Notes of when things happened while a mail opens, for the test tools that measure how Mail feels.
/// Nothing is kept unless a test asked for it.
@MainActor
enum MailPerf {
    static var recording = false
    private static var began = CACurrentMediaTime()
    private(set) static var marks: [(name: String, at: Double)] = []

    static func start() {
        began = CACurrentMediaTime()
        marks = []
        recording = true
    }

    static func mark(_ name: @autoclosure () -> String) {
        guard recording else { return }
        marks.append((name(), (CACurrentMediaTime() - began) * 1000))
    }

    static func stop() -> String {
        recording = false
        return marks.map { "\(String(format: "%6.0f", $0.at)) ms  \($0.name)" }.joined(separator: "\n")
    }
}

#if DEBUG
/// How long the main thread kept something waiting: a small job is handed to it again and again from another thread.
final class MailHitchMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [Double] = []
    private var running = false
    private var began = 0.0

    func start() {
        lock.lock(); waits = []; running = true; lock.unlock()
        began = CACurrentMediaTime()
        Thread.detachNewThread { [self] in
            while true {
                lock.lock(); let go = running; lock.unlock()
                if !go { return }
                let sent = CACurrentMediaTime()
                let done = DispatchSemaphore(value: 0)
                CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { done.signal() }
                CFRunLoopWakeUp(CFRunLoopGetMain())
                done.wait()
                let waited = (CACurrentMediaTime() - sent) * 1000
                lock.lock(); waits.append(waited); lock.unlock()
                usleep(3000)
            }
        }
    }

    func stop() -> String {
        lock.lock(); running = false; let all = waits; lock.unlock()
        let seconds = CACurrentMediaTime() - began
        let over = { (limit: Double) in all.filter { $0 > limit }.count }
        let held = all.filter { $0 > 17 }.reduce(0, +)
        return "main thread over \(String(format: "%.1f", seconds))s: worst=\(String(format: "%.0f", all.max() ?? 0))ms "
            + "over17=\(over(17)) over34=\(over(34)) over100=\(over(100)) over250=\(over(250)) heldInAll=\(String(format: "%.0f", held))ms"
    }
}

@MainActor
enum MailPerfTools {
    private static var churn: Task<Void, Never>?
    static var churned = 0

    // MARK: Made-up mail

    private static let people: [(String, String)] = [
        ("Mira Okafor", "mira@northwind.example"), ("Ben Castell", "ben@northwind.example"), ("Dana Whitlow", "dana@harbourlane.example"),
        ("Carla Reyes", "carla@harbourlane.example"), ("Tomas Linde", "tomas@fernhill.example"), ("Priya Nair", "priya@fernhill.example"),
    ]

    private static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f.string(from: date)
    }

    private static func words(_ seed: Int, _ count: Int) -> String {
        let stock = ["the", "contract", "draft", "numbers", "for", "next", "week", "harbour", "lane", "invoice", "we", "should", "check", "with", "legal",
                     "before", "friday", "budget", "looks", "fine", "to", "me", "can", "you", "send", "updated", "plan", "thanks", "meeting", "moved"]
        return (0..<count).map { stock[(seed &* 31 &+ $0 &* 17) % stock.count] }.joined(separator: " ")
    }

    /// A page the way a shop's newsletter is built: tables in tables, with styles on every cell.
    private static func newsletter(_ n: Int) -> String {
        var rows = ""
        for row in 0..<36 {
            rows += "<tr><td style=\"padding:12px 18px;border-bottom:1px solid #eee;font-family:Helvetica,Arial,sans-serif;font-size:14px;color:#333\">"
                + "<table width=\"100%\" cellpadding=\"0\" cellspacing=\"0\"><tr><td width=\"96\"><img src=\"http://127.0.0.1:11080/p/\(n)-\(row).png\" width=\"80\" height=\"80\" alt=\"\"></td>"
                + "<td style=\"font-size:14px;line-height:20px\"><b>Offer \(row + 1)</b><br>\(words(n + row, 26))<br><a href=\"https://shop.example/item/\(n)/\(row)\">See it</a></td></tr></table></td></tr>"
        }
        return "<html><body style=\"margin:0;background:#f4f4f4\"><table width=\"100%\" cellpadding=\"0\" cellspacing=\"0\"><tr><td align=\"center\">"
            + "<table width=\"600\" cellpadding=\"0\" cellspacing=\"0\" style=\"background:#fff\"><tr><td style=\"padding:24px 18px;font:bold 22px Helvetica,Arial,sans-serif\">This week at the shop, no. \(n)</td></tr>"
            + rows + "</table></td></tr></table></body></html>"
    }

    private static func source(from: (String, String), to: [(String, String)], cc: [(String, String)] = [], subject: String, id: String, reply: String = "",
                               refs: [String] = [], date: Date, html: String?, text: String, list: Bool = false) -> Data {
        var head = "From: \(from.0) <\(from.1)>\r\nTo: \(to.map { "\($0.0) <\($0.1)>" }.joined(separator: ", "))\r\n"
        if !cc.isEmpty { head += "Cc: \(cc.map { "\($0.0) <\($0.1)>" }.joined(separator: ", "))\r\n" }
        head += "Subject: \(subject)\r\nMessage-ID: <\(id)>\r\nDate: \(stamp(date))\r\n"
        if !reply.isEmpty { head += "In-Reply-To: <\(reply)>\r\n" }
        if !refs.isEmpty { head += "References: \(refs.map { "<\($0)>" }.joined(separator: " "))\r\n" }
        if list { head += "List-Unsubscribe: <https://shop.example/stop>\r\nList-Id: <news.shop.example>\r\n" }
        head += "MIME-Version: 1.0\r\n"
        guard let html else { return Data((head + "Content-Type: text/plain; charset=utf-8\r\n\r\n" + text.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n").utf8) }
        let edge = "keaperf" + String(id.unicodeScalars.filter { $0.properties.isAlphabetic || (0x30...0x39).contains($0.value) }.prefix(24).map(Character.init))
        return Data((head + "Content-Type: multipart/alternative; boundary=\"\(edge)\"\r\n\r\n--\(edge)\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n"
            + text.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n--\(edge)\r\nContent-Type: text/html; charset=utf-8\r\n\r\n" + html + "\r\n--\(edge)--\r\n").utf8)
    }

    /// A conversation where everybody answers everybody, each mail carrying all the mail before it, the way
    /// the common mail programs quote: lines with ">", Gmail's boxes, Outlook's "From: Sent: To:" block, Apple Mail's.
    static func chain(_ name: String, length: Int, me: (String, String), newest: Date) -> [Data] {
        var out: [Data] = []
        var ids: [String] = []
        var lastText = "", lastHTML = "", lastFrom = people[0], lastDate = newest
        for step in 0..<length {
            let from = step % 4 == 3 ? me : people[(step * 2 + step / 3) % people.count]
            var to = people.filter { $0.1 != from.1 }.prefix(3 + step % 2).map { $0 }
            if from.1 != me.1 { to.insert(me, at: 0) }
            let cc = step > 2 ? [people[(step + 4) % people.count]].filter { one in one.1 != from.1 && !to.contains { $0.1 == one.1 } } : []
            let date = newest.addingTimeInterval(Double(step - length + 1) * 5400)
            let id = "\(name)-\(step)@perf.example"
            let fresh = "Hi all,\n\n" + words(step * 7 + name.count, 28 + step * 3) + ".\n\n" + words(step * 11, 18) + "?\n\nBest,\n" + from.0.split(separator: " ")[0]
            let freshHTML = fresh.components(separatedBy: "\n").map { "<div>\($0.isEmpty ? "<br>" : $0)</div>" }.joined()
            var text = fresh, html: String? = nil
            // The answer goes to the mail before it, or (now and then) to an older one, as happens when two people answer at once.
            let parent = step > 3 && step % 5 == 0 ? step - 2 : step - 1
            if step > 0 {
                let said = "On \(stamp(lastDate)), \(lastFrom.0) <\(lastFrom.1)> wrote:"
                switch step % 4 {
                case 0:
                    text = fresh + "\n\n" + said + "\n" + lastText.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
                case 1:
                    html = "<div dir=\"ltr\">\(freshHTML)</div><br><div class=\"gmail_quote\"><div dir=\"ltr\" class=\"gmail_attr\">\(said.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;"))<br></div>"
                        + "<blockquote class=\"gmail_quote\" style=\"margin:0px 0px 0px 0.8ex;border-left:1px solid rgb(204,204,204);padding-left:1ex\">\(lastHTML)</blockquote></div>"
                case 2:
                    html = "<html><body><div class=\"WordSection1\">\(freshHTML.replacingOccurrences(of: "<div>", with: "<p class=\"MsoNormal\">").replacingOccurrences(of: "</div>", with: "</p>"))"
                        + "<div><div style=\"border:none;border-top:solid #E1E1E1 1.0pt;padding:3.0pt 0cm 0cm 0cm\"><p class=\"MsoNormal\"><b>From:</b> \(lastFrom.0) &lt;\(lastFrom.1)&gt;<br><b>Sent:</b> \(stamp(lastDate))<br>"
                        + "<b>To:</b> everyone<br><b>Subject:</b> RE: \(name)</p></div></div>\(lastHTML)</div></body></html>"
                default:
                    html = "<html><body style=\"overflow-wrap:break-word\">\(freshHTML)<br><blockquote type=\"cite\"><div>\(said.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;"))</div><br>\(lastHTML)</blockquote></body></html>"
                }
            } else {
                html = "<html><body>\(freshHTML)</body></html>"
            }
            out.append(source(from: from, to: to, cc: cc, subject: (step == 0 ? "" : "Re: ") + name, id: id, reply: step > 0 ? ids[parent] : "",
                              refs: Array(ids.prefix(parent + 1)), date: date, html: html, text: text))
            ids.append(id)
            lastText = text
            lastHTML = html.map { $0.replacingOccurrences(of: "<html><body>", with: "").replacingOccurrences(of: "</body></html>", with: "") }
                ?? text.components(separatedBy: "\n").map { "<div>\($0.isEmpty ? "<br>" : $0)</div>" }.joined()
            lastFrom = from
            lastDate = date
        }
        return out
    }

    /// "fill|2000": that many made-up mails land in the first account's inbox, with a few long conversations among them.
    static func fill(_ count: Int) async -> String {
        let mail = MailModel.shared
        guard let account = mail.accounts.first else { return "no account" }
        let store = mail.store, own = mail.ownAddresses
        // With no mail server behind the test, there is no inbox yet.
        if store.mailboxes(account: account.id).isEmpty { store.saveMailboxes(account: account.id, [KeaCore.MailBox(account: account.id, path: "INBOX", name: "Inbox", role: "inbox")]) }
        let inbox = store.mailboxes(account: account.id).first { $0.role == "inbox" }?.path ?? "INBOX"
        let me = (account.name, account.address)
        let began = Date()
        let run = UUID().uuidString.prefix(6)
        let added = await Task.detached(priority: .userInitiated) { () -> Int in
            var added = 0
            let now = Date()
            for n in 0..<count {
                let date = now.addingTimeInterval(-Double(n) * 2700 - 600)
                let raw: Data
                switch n % 5 {
                case 0, 1:
                    raw = await source(from: ("The Shop", "news@shop.example"), to: [me], subject: "This week at the shop, no. \(n)", id: "news-\(run)-\(n)@perf.example",
                                       date: date, html: newsletter(n), text: words(n, 200), list: true)
                default:
                    let who = await people[n % people.count]
                    raw = await source(from: who, to: [me], subject: "Note \(n): " + words(n, 4), id: "note-\(run)-\(n)@perf.example", date: date, html: nil, text: words(n, 90))
                }
                if store.addLocal(MailDigest.incoming(source: raw, own: own), raw: raw, account: account.id, mailbox: inbox, own: own) != nil { added += 1 }
            }
            let sent = store.mailboxes(account: account.id).first { $0.role == "sent" }?.path ?? inbox
            for (index, length) in [14, 9, 6, 22].enumerated() {
                for raw in await chain("Harbour Lane plan \(run) \(index + 1)", length: length, me: me, newest: now.addingTimeInterval(-Double(index) * 900)) {
                    // Your own answers lie in Sent, as they do with a real account.
                    let incoming = MailDigest.incoming(source: raw, own: own)
                    let box = own.contains(incoming.from.address.lowercased()) ? sent : inbox
                    if store.addLocal(incoming, raw: raw, account: account.id, mailbox: box, own: own) != nil { added += 1 }
                }
            }
            return added
        }.value
        mail.reload()
        return "added=\(added) in \(String(format: "%.1f", Date().timeIntervalSince(began)))s threads=\(mail.threads.count)"
    }

    /// "churn|20": for that many seconds mail keeps coming in behind the screen, the way a fetch of old mail and a
    /// model that sorts do it: the store is written to all the time, and the lists are told about it.
    static func startChurn(_ seconds: Double) {
        churn?.cancel()
        churned = 0
        let mail = MailModel.shared
        guard let account = mail.accounts.first else { return }
        let store = mail.store, own = mail.ownAddresses
        let box = store.mailboxes(account: account.id).first { $0.role == "archive" }?.path ?? store.mailboxes(account: account.id).first { $0.role == "inbox" }?.path ?? "INBOX"
        let me = (account.name, account.address)
        let run = UUID().uuidString.prefix(6)
        churn = Task.detached(priority: .utility) {
            let end = Date().addingTimeInterval(seconds)
            var n = 0
            while Date() < end, !Task.isCancelled {
                // A batch of old mail lands at once, as a fetch brings it.
                var last: Int64?
                for _ in 0..<25 {
                    n += 1
                    let raw = await source(from: ("The Shop", "news@shop.example"), to: [me], subject: "Old news \(n)", id: "old-\(run)-\(n)@perf.example",
                                           date: Date().addingTimeInterval(-86400 * 400 - Double(n) * 60), html: newsletter(n), text: words(n, 200), list: true)
                    last = store.addLocal(MailDigest.incoming(source: raw, own: own), raw: raw, account: account.id, mailbox: box, own: own)
                }
                let done = n, id = last
                await MainActor.run {
                    churned = done
                    mail.debugHeard(.old(account: account.id))
                    if let id { mail.debugHeard(.body(id: id)) }
                    // A model put a mail in another group.
                    mail.reloadSoon()
                }
            }
        }
    }

    static func stopChurn() { churn?.cancel(); churn = nil }

    // MARK: Scrolling

    static func scrollViews() -> [NSScrollView] {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 700 && !($0.title == "Settings" || $0.title == "Mail") }) ?? NSApp.mainWindow,
              let root = window.contentView else { return [] }
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView, !(view is MailTextScroll), scroll.frame.height > 200 { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found.sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    static func listScrolls() -> String {
        scrollViews().enumerated().map { index, scroll in
            let frame = scroll.convert(scroll.bounds, to: nil)
            return "\(index): x=\(Int(frame.minX)) w=\(Int(frame.width)) h=\(Int(frame.height)) page=\(Int(scroll.documentView?.frame.height ?? 0))"
        }.joined(separator: "\n")
    }

    /// Scrolls a list down and back up in small steps, and says how long the main thread kept the screen waiting meanwhile.
    static func scroll(_ index: Int, seconds: Double, far: CGFloat = 12000) async -> String {
        let all = scrollViews()
        guard all.indices.contains(index) else { return "no such list\n" + listScrolls() }
        let scroll = all[index], clip = scroll.contentView
        let meter = MailHitchMeter()
        meter.start()
        let began = CACurrentMediaTime()
        var steps = 0, worst = 0.0, last = began
        while true {
            let now = CACurrentMediaTime()
            worst = max(worst, (now - last) * 1000)
            last = now
            let part = (now - began) / seconds
            if part >= 1 { break }
            let bottom = min(far, max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height))
            let at = part < 0.5 ? part * 2 : (1 - part) * 2
            clip.scroll(to: NSPoint(x: 0, y: bottom * at))
            scroll.reflectScrolledClipView(clip)
            steps += 1
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
        return "steps=\(steps) (\(String(format: "%.0f", Double(steps) / seconds)) a second) worstStep=\(String(format: "%.0f", worst))ms page=\(Int(scroll.documentView?.frame.height ?? 0))\n" + meter.stop()
    }

    /// Opens the conversation at `index` of the list and says what happened when, until every open mail has its height.
    static func open(_ index: Int) async -> String {
        let mail = MailModel.shared
        guard mail.threads.indices.contains(index) else { return "no such row" }
        mail.openID = nil
        try? await Task.sleep(nanoseconds: 300_000_000)
        let meter = MailHitchMeter()
        meter.start()
        MailPerf.start()
        MailPerf.mark("click")
        mail.composer = nil
        mail.openID = mail.threads[index].id
        var quiet = 0
        var seen = 0
        for _ in 0..<160 {
            try? await Task.sleep(nanoseconds: 25_000_000)
            if MailPerf.marks.count == seen { quiet += 1 } else { quiet = 0; seen = MailPerf.marks.count }
            let open = mail.messages.filter { mail.expanded.contains($0.id) }
            let sized = open.allSatisfy { one in MailPerf.marks.contains { $0.name.hasPrefix("height \(one.id) ") } }
            if !open.isEmpty, sized, quiet >= 24 { break }
        }
        let marks = MailPerf.stop()
        return "mails=\(mail.messages.count) open=\(mail.expanded.count) spareViews=\(MailPagePool.shared.spareCount)\n\(marks)\n\(meter.stop())"
    }

    static func run(_ parts: [String]) async -> String {
        func part(_ index: Int) -> String { parts.indices.contains(index) ? parts[index] : "" }
        switch part(0) {
        case "fill": return await fill(Int(part(1)) ?? 1000)
        case "leave":  // "leave|address": asks a stand-in list on this Mac to stop, as after a yes. "leave" says how it stands.
            guard let message = MailModel.shared.messages.last else { return "no mail is open" }
            if let url = URL(string: part(1)), url.host == "127.0.0.1" {
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                MailActions.leave(message, with: request)
            }
            return "leaving=\(MailModel.shared.leaving[MailLeave.key(message)].map { "\($0)" } ?? "-") toast=\(AppModel.shared.browser.toast ?? "-")"
        case "churn":
            startChurn(Double(part(1)) ?? 20)
            return "churn started"
        case "churn_stop":
            stopChurn()
            return "churned=\(churned)"
        case "lists": return listScrolls()
        case "scroll": return await scroll(Int(part(1)) ?? 0, seconds: Double(part(2)) ?? 4, far: CGFloat(Double(part(3)) ?? 12000))
        case "open": return await open(Int(part(1)) ?? 0)
        case "idle":
            let meter = MailHitchMeter()
            meter.start()
            try? await Task.sleep(nanoseconds: UInt64((Double(part(1)) ?? 5) * 1_000_000_000))
            return meter.stop() + " churned=\(churned)"
        case "scrollto":  // "scrollto|3|900": that list, scrolled to that many points from its top
            let all = scrollViews()
            guard let index = Int(part(1)), all.indices.contains(index) else { return listScrolls() }
            let scroll = all[index], clip = scroll.contentView
            // What lies over the end of the list, as the reply box does, can be scrolled free.
            let bottom = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height + scroll.contentInsets.bottom)
            clip.scroll(to: NSPoint(x: 0, y: min(bottom, CGFloat(Double(part(2)) ?? 0))))
            scroll.reflectScrolledClipView(clip)
            return "at=\(Int(clip.bounds.minY)) of \(Int(bottom))"
        case "quote":  // "quote|open" or "quote|close": the folded quote of every mail on screen, and how tall each page is after
            var pages: [MailWebView] = []
            func walk(_ view: NSView) { if let page = view as? MailWebView { pages.append(page) } else { view.subviews.forEach(walk) } }
            NSApp.windows.filter(\.isVisible).forEach { $0.contentView.map(walk) }
            var out: [String] = []
            for page in pages {
                let before = page.frame.height
                let had = try? await page.evaluateJavaScript("(function(){var d=document.querySelector('details.kea-quote');if(!d)return 'none';d.open=\(part(1) == "close" ? "false" : "true");return 'set'})()", in: nil, contentWorld: MailPagePool.world)
                try? await Task.sleep(nanoseconds: 400_000_000)
                out.append("quote=\(had as? String ?? "?") height \(Int(before)) -> \(Int(page.frame.height))")
            }
            return out.joined(separator: "\n")
        case "quotes":  // each mail of the open conversation: whether its quote is folded, and how its words start
            let mail = MailModel.shared
            return mail.messages.enumerated().map { index, one in
                let body = mail.bodies[one.id]
                return "\(index + 1) id=\(one.id) open=\(mail.expanded.contains(one.id)) folded=\(body.map { "\($0.foldedQuote)" } ?? "-") mine=\(one.mine) plain=\(body.map { "\($0.isPlain)" } ?? "-") from=\(one.from.shown) words=“\(mail.store.words(of: one.id, limit: 50).replacingOccurrences(of: "\n", with: " "))”"
            }.joined(separator: "\n")
        case "page":  // "page|3|/path": the page of the third mail of the open conversation, written to a file
            let mail = MailModel.shared
            guard let index = Int(part(1)), mail.messages.indices.contains(index - 1), let body = mail.bodies[mail.messages[index - 1].id] else { return "no such mail, or not read yet" }
            try? body.html.write(toFile: part(2), atomically: true, encoding: .utf8)
            return "wrote \(body.html.utf8.count) bytes"
        case "people":  // "people|1": mails opened from now on list everybody on them
            DebugState.mailPeopleOpen = part(1) == "1"
            return "people=\(DebugState.mailPeopleOpen)"
        case "order":  // "order|newest" or "order|oldest"
            MailModel.shared.prefs.newestFirst = part(1) == "newest"
            return "newestFirst=\(MailModel.shared.prefs.newestFirst)"
        case "unfold":  // "unfold|all" or "unfold|newest"
            MailModel.shared.unfoldAll(part(1) == "all")
            return "open=\(MailModel.shared.expanded.count)"
        case "find":  // "find|words": which row of the list has these words in its subject
            let at = MailModel.shared.threads.firstIndex { $0.latest.subject.localizedCaseInsensitiveContains(part(1)) }
            return at.map { "row=\($0) count=\(MailModel.shared.threads[$0].count)" } ?? "not in the list"
        default: return "fill|n, churn|seconds, churn_stop, lists, scroll|index|seconds, open|row, idle|seconds, find|words"
        }
    }
}
#endif
