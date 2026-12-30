import AppKit
import KeaCore
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// What mail and the browser know about each other, kept where views can watch it.
@MainActor @Observable
final class MailTies {
    static let shared = MailTies()

    struct Link: Equatable {
        var url: URL
        var from: String
        var mail: Int64
        var at = Date()
    }

    /// A sign-in link that arrived for the site a tab is on, by tab.
    var links: [String: Link] = [:]
    /// How much mail there is from a site, by site. Emptied whenever mail changes.
    @ObservationIgnored private var counts: [String: Int] = [:]
    /// Goes up when mail changes, so views that show counts look again.
    private(set) var stamp = 0

    func changed() {
        counts = [:]
        stamp += 1
    }

    func count(from site: String) -> Int {
        _ = stamp
        if let known = counts[site] { return known }
        let found = MailModel.shared.store.count(.site(site))
        counts[site] = found
        return found
    }
}

/// Where Mail meets the browser: codes and sign-in links for the site you are on, mail from this site,
/// pages and files going into a mail, and a PDF from a mail going back signed.
@MainActor
enum MailBrowserTies {
    private static var mail: MailModel { .shared }
    private static var app: AppModel { .shared }

    /// The site a tab is on, as mail knows senders: "fernhill.example" for "app.fernhill.example".
    static func site(of tab: WebTab?) -> String? {
        guard let url = tab?.url, ["http", "https"].contains(url.scheme ?? ""), let host = url.host?.lowercased() else { return nil }
        let site = PublicSuffix.registrableDomain(of: host)
        return site.isEmpty ? host : site
    }

    // MARK: New mail

    /// New mail came in: a code for a box that waits, or a sign-in link for an open tab.
    static func arrived(_ ids: [Int64]) {
        MailTies.shared.changed()
        guard mail.prefs.fillCodes else { return }
        for row in ids.compactMap({ mail.store.message(id: $0) }) where !row.mine {
            if !row.code.isEmpty {
                Autofill.codeArrived(from: row.from.domain)
            } else if let url = URL(string: row.link), url.scheme == "https", let host = url.host {
                // Only a tab already on the site the link leads to gets the offer.
                let tabs = app.desks.flatMap(\.tabs).filter { tab in
                    guard let open = tab.url?.host, !tab.isStartPage else { return false }
                    return PublicSuffix.sameSite(open, host)
                }
                guard let tab = tabs.first(where: { $0.id == app.browser.tab?.id }) ?? tabs.first else { continue }
                MailTies.shared.links[tab.id] = MailTies.Link(url: url, from: row.from.shown, mail: row.id)
                app.toast("A sign-in link from \(row.from.shown) arrived. Click the envelope on its tab to open it there.")
            }
        }
    }

    // MARK: Sign-in codes

    /// Codes from mail of the last quarter hour, for a page on this host. Only mail from the same site counts.
    static func codes(for host: String) -> [MailRow] {
        guard mail.enabled, mail.prefs.fillCodes, !mail.accounts.isEmpty else { return [] }
        let found = mail.store.recentSigns(since: Date().addingTimeInterval(-15 * 60))
        return Array(found.filter { !$0.code.isEmpty && PublicSuffix.sameSite($0.from.domain, host) }.prefix(2))
    }

    static func codeTitle(_ row: MailRow) -> String {
        let code = row.code
        let shown = code.count == 6 && code.allSatisfy(\.isNumber) ? "\(code.prefix(3)) \(code.dropFirst(3))" : code
        return "Code from Mail  \(shown)  ·  \(row.from.shown), \(MailFormat.short(row.date))"
    }

    /// A code or a sign-in link from this mail was used: the mail has done its job.
    static func used(_ row: MailRow) {
        mail.setRead(true, mails: [row])
        if mail.prefs.trashUsedCodes { mail.trashQuietly(row) }
    }

    static func openLink(for tab: WebTab) {
        guard let link = MailTies.shared.links.removeValue(forKey: tab.id) else { return }
        app.browser.select(tab)
        tab.load(link.url)
        if let row = mail.store.message(id: link.mail) { used(row) }
    }

    // MARK: Things from the browser, into a mail

    static func tabs() -> [WebTab] {
        app.browser.desk.tabs.filter { !$0.isStartPage && ["http", "https"].contains($0.url?.scheme ?? "") }
    }

    static func label(_ tab: WebTab) -> String {
        let title = tab.title.trimmingCharacters(in: .whitespaces)
        return String((title.isEmpty ? (tab.url?.host ?? "Page") : title).prefix(60))
    }

    static func addLink(of tab: WebTab, to composer: MailComposer) {
        guard let url = tab.url else { return }
        // The address goes in without the tracking tags sites add to it.
        let clean = MailLinks.clean(url).absoluteString
        let line = label(tab) + "\n" + clean
        composer.text = composer.text.isEmpty ? line : line + "\n\n" + composer.text
        if composer.subject.isEmpty { composer.subject = label(tab) }
        composer.changed()
    }

    static func attachPDF(of tab: WebTab, to composer: MailComposer) {
        Task {
            do {
                let data = try await tab.webView.pdf(configuration: WKPDFConfiguration())
                composer.files.append(MailDraftFile(name: WebTab.fileName(tab.title) + ".pdf", type: "application/pdf", data: data, note: "From " + (tab.url?.host ?? "a tab")))
                if composer.subject.isEmpty { composer.subject = label(tab) }
                composer.changed()
            } catch {
                app.toast("That page could not be made into a PDF: \(error.localizedDescription)")
            }
        }
    }

    static func attachPicture(of tab: WebTab, to composer: MailComposer) {
        Task {
            guard let image = await PageCapture.visible(tab), let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else {
                app.toast("Kea could not take a picture of that tab. Open the tab once, then try again.")
                return
            }
            composer.files.append(MailDraftFile(name: WebTab.fileName(tab.title) + ".png", type: "image/png", data: png, note: "Picture of " + (tab.url?.host ?? "a tab")))
            composer.changed()
        }
    }

    struct DownloadChoice {
        var name: String
        var file: URL
        var note: String
    }

    static func recentDownloads() -> [DownloadChoice] {
        Downloads.shared.items.filter { $0.state == .done }.sorted { $0.created > $1.created }.prefix(8).compactMap { item in
            guard let file = item.file, FileManager.default.fileExists(atPath: file.path) else { return nil }
            return DownloadChoice(name: item.name, file: file, note: item.url.host.map { "From " + $0 } ?? "")
        }
    }

    static func boardItems() -> [ClipsModel.Clip] {
        Array(app.clips.clips.filter { $0.desk == app.browser.desk.id }.sorted { $0.date > $1.date }.prefix(10))
    }

    static func label(_ clip: ClipsModel.Clip) -> String {
        let words = clip.isPicture ? "Picture: " + clip.title : (clip.text.isEmpty ? clip.title : clip.text)
        return String(words.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces).prefix(60))
    }

    static func add(_ clip: ClipsModel.Clip, to composer: MailComposer) {
        if clip.isPicture, let name = clip.image, let folder = app.clips.pictures {
            composer.attach(folder.appendingPathComponent(name), note: "From your board")
            return
        }
        var lines = clip.text
        if !clip.url.isEmpty { lines += (lines.isEmpty ? "" : "\n") + clip.url }
        composer.text = composer.text.isEmpty ? lines : composer.text + "\n\n" + lines
        composer.changed()
    }

    /// File › Mail This Page: a new mail with the page's name and address in it.
    static func mailPage() {
        guard let tab = app.browser.tab, tabs().contains(where: { $0.id == tab.id }) else { return }
        guard !mail.accounts.isEmpty else {
            app.browser.showMail()
            mail.adding = MailAddModel()
            return
        }
        let from = mail.accounts.first { $0.deskID == tab.desk.id }?.id ?? mail.accounts[0].id
        let composer = MailComposer(account: from)
        addLink(of: tab, to: composer)
        app.browser.showMail()
        mail.compose(composer)
    }

    // MARK: A PDF from a mail, sent back signed

    /// PDFs opened from a mail, by the copy's path.
    private static var sources: [String: Int64] = [:]

    static func cameFrom(_ message: MailRow, file: URL) {
        sources[file.standardizedFileURL.path] = message.id
    }

    static func source(of file: URL?) -> MailRow? {
        guard let file, let id = sources[file.standardizedFileURL.path] else { return nil }
        return mail.store.message(id: id)
    }

    /// Answers the mail a PDF came with, the PDF attached as it is now: filled in, marked up, signed.
    static func replySigned(_ pdf: PDFEditorModel) {
        guard let message = source(of: pdf.file) else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kea-mail-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let base = (pdf.name as NSString).deletingPathExtension
        let copy = folder.appendingPathComponent(MailActions.safeName((base.isEmpty ? "Document" : base) + " signed.pdf"))
        guard pdf.write(to: copy), let data = try? Data(contentsOf: copy),
              let composer = MailActions.replyComposer(all: false, to: message, text: "") else {
            app.toast("The PDF could not be made ready to send.")
            return
        }
        composer.files.append(MailDraftFile(name: copy.lastPathComponent, type: "application/pdf", data: data, note: "Signed in Kea"))
        app.browser.showMail()
        mail.compose(composer)
    }
}

// MARK: - Views in the browser

/// On a tab: a sign-in link for its site has arrived by mail.
struct TabMail: View {
    let tab: WebTab
    var tint: Color?
    var size: CGFloat = 11

    static func shows(for tab: WebTab) -> Bool {
        guard let link = MailTies.shared.links[tab.id] else { return false }
        return Date().timeIntervalSince(link.at) < 15 * 60
    }

    var body: some View {
        if TabMail.shows(for: tab), let link = MailTies.shared.links[tab.id] {
            Button { MailBrowserTies.openLink(for: tab) } label: { Image(systemName: "envelope.badge.fill") }
                .buttonStyle(CloseButtonStyle(tint: tint, iconSize: size, weight: .regular))
                .help("A sign-in link from \(link.from) arrived. Click to open it in this tab.")
                .accessibilityLabel("Open the sign-in link from \(link.from)")
                .contextMenu {
                    Button("Open the Sign-in Link Here") { MailBrowserTies.openLink(for: tab) }
                    Button("Show the Mail") { MailModel.shared.show(link.mail) }
                    Button("Dismiss") { MailTies.shared.links[tab.id] = nil }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
        }
    }
}

/// In the address bar: there is mail from the site you are on. Opens it beside the page.
struct MailSiteButton: View {
    let tab: WebTab
    @Environment(\.browser) private var browser
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        let mail = MailModel.shared
        if mail.enabled, !mail.accounts.isEmpty, !browser.ghost, let site = MailBrowserTies.site(of: tab), MailTies.shared.count(from: site) > 0 {
            let open = browser.isOpen(MailPlugin.sitePanel)
            Button { browser.togglePanel(MailPlugin.sitePanel) } label: {
                Image(systemName: open ? "envelope.open.fill" : "envelope.fill")
                    .font(.system(size: 12, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 26, height: 26)
                    .background(chrome.ink.opacity(hovering ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(0.8)
            .onHover { hovering = $0 }
            .help(open ? "Hide the mail from \(site)" : "Show your mail from \(site) beside the page")
            .accessibilityLabel("Mail from \(site)")
        }
    }
}

/// The side panel: your mail from the site of the open tab.
struct MailSitePanel: View {
    @Environment(\.browser) private var browser
    @Environment(\.theme) private var theme
    private let mail = MailModel.shared

    var body: some View {
        let site = MailBrowserTies.site(of: browser.tab)
        let rows: [MailThreadRow] = {
            _ = MailTies.shared.stamp
            guard let site else { return [] }
            return mail.store.threads(.site(site), limit: 40)
        }()
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mail from This Site").font(theme.font(1, weight: .semibold)).foregroundStyle(theme.ink)
                    Text(site ?? "Open a web page to see its mail").font(theme.font(-1)).foregroundStyle(theme.ink.opacity(0.6)).lineLimit(1)
                }
                .padding(.top, 4)
                Spacer(minLength: 0)
                Button { browser.hidePanel(MailPlugin.sitePanel) } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Close").accessibilityLabel("Close Mail from This Site")
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.top, 10)
            .padding(.bottom, 10)
            if rows.isEmpty {
                Text(site == nil ? "" : "No mail from \(site ?? "") in your accounts.")
                    .font(theme.font()).foregroundStyle(theme.ink.opacity(0.6))
                    .padding(.horizontal, 14)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { row in MailSiteRow(row: row) }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // The envelope that opened this is gone on a site with no mail, so the panel goes with it.
        .onChange(of: site) { _, site in
            if site.map({ MailTies.shared.count(from: $0) }) ?? 0 == 0 { browser.hidePanel(MailPlugin.sitePanel) }
        }
    }
}

private struct MailSiteRow: View {
    let row: MailThreadRow
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button { MailModel.shared.show(row.latest.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if row.unread > 0 { Circle().fill(theme.accent).frame(width: 6, height: 6) }
                    Text(row.latest.subject.isEmpty ? "(no subject)" : row.latest.subject)
                        .font(theme.font(weight: row.unread > 0 ? .medium : .regular)).foregroundStyle(theme.ink).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(MailFormat.short(row.latest.date)).font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5)).lineLimit(1)
                }
                Text(row.latest.snippet.isEmpty ? row.latest.from.shown : row.latest.snippet)
                    .font(theme.font(-1)).foregroundStyle(theme.ink.opacity(0.6)).lineLimit(2).multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.ink.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open this conversation in Mail")
    }
}

/// The sidebar's Mail section: the newest mail, a click away from any desk.
struct MailSection: View {
    @Environment(\.theme) private var theme
    private let mail = MailModel.shared

    var body: some View {
        let rows: [MailRow] = {
            _ = MailTies.shared.stamp
            return mail.store.newest(limit: 3)
        }()
        VStack(alignment: .leading, spacing: 2) {
            if rows.isEmpty {
                Text("No mail yet").font(theme.font(-1)).foregroundStyle(theme.ink.opacity(0.55)).padding(.horizontal, 9).frame(height: 26)
            }
            ForEach(rows) { row in MailSectionRow(row: row) }
        }
    }
}

private struct MailSectionRow: View {
    let row: MailRow
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button { MailModel.shared.show(row.id) } label: {
            HStack(spacing: 9) {
                Image(systemName: row.seen ? "envelope.open.fill" : "envelope.fill")
                    .font(.system(size: 11, weight: .semibold)).frame(width: 18, height: 18)
                    .foregroundStyle(theme.ink.opacity(row.seen ? 0.45 : 0.75))
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.from.shown).font(theme.font(weight: row.seen ? .regular : .medium)).foregroundStyle(theme.ink).lineLimit(1)
                    Text(row.subject.isEmpty ? "(no subject)" : row.subject).font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.55)).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(MailFormat.short(row.date)).font(theme.font(-2)).foregroundStyle(theme.ink.opacity(0.5)).monospacedDigit()
            }
            .padding(.horizontal, 9)
            .frame(height: 38)
            .background(theme.ink.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(row.from.shown): \(row.subject)")
    }
}

/// Over a PDF that came with a mail: send it back, as it is now.
struct MailPDFStrip: View {
    let model: PDFEditorModel
    @Environment(\.theme) private var theme

    var body: some View {
        if let message = MailBrowserTies.source(of: model.file) {
            HStack(spacing: 10) {
                Image(systemName: "envelope.fill").font(.system(size: 11, weight: .medium)).foregroundStyle(theme.ink.opacity(0.6))
                Text("This PDF came with a mail from \(message.from.shown).").font(theme.font(-1)).foregroundStyle(theme.ink.opacity(0.75)).lineLimit(1)
                Spacer(minLength: 8)
                Button("Reply with Signed Copy") { MailBrowserTies.replySigned(model) }
                    .buttonStyle(BarButtonStyle())
                    .help("Answers the mail with this PDF attached, with what you filled in and signed.")
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            Rectangle().fill(theme.line).frame(height: 1)
        }
    }
}
