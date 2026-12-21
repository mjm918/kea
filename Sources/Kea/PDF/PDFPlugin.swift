import AppKit
import PDFKit
import WebKit
import KeaCore
import UniformTypeIdentifiers

/// Opens the PDF on a tab's page in Kea's editor.
///
/// A PDF from the web is shown by the page's own viewer first, which runs shut off from the rest of the Mac.
/// The editor reads the file inside Kea itself, so it opens when you ask for it. A PDF from your own disk
/// opens in the editor straight away.
/// Watches the redirects of the request that fetches a PDF, so the tab's cookies stay with their site.
private final class PDFFetchGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let first: URL
    private let cookies: [HTTPCookie]

    init(first: URL, cookies: [HTTPCookie]) {
        self.first = first
        self.cookies = cookies
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        CookieMatch.redirected(request, from: first, cookies: cookies)
    }
}

extension WebTab {
    /// The bytes of the PDF this tab shows.
    private func pdfData(from url: URL) async -> Data? {
        if url.isFileURL { return try? Data(contentsOf: url) }
        // The copy the page already has: no second request, and it works behind a sign-in.
        let selector = NSSelectorFromString("_getMainResourceDataWithCompletionHandler:")
        if webView.responds(to: selector), let method = class_getInstanceMethod(type(of: webView), selector) {
            typealias Reply = @convention(block) (NSData?, NSError?) -> Void
            // WebKit calls back later, so the block must be allowed to outlive this call.
            typealias Ask = @convention(c) (AnyObject, Selector, @escaping Reply) -> Void
            let ask = unsafeBitCast(method_getImplementation(method), to: Ask.self)
            let view = webView
            let data: Data? = await withCheckedContinuation { waiting in
                ask(view, selector) { data, _ in waiting.resume(returning: data as Data?) }
            }
            if let data, Self.looksLikePDF(data) { return data }
        }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        var request = URLRequest(url: url)
        // The tab's cookies go with the request as the page itself would send them, and no further:
        // the site and path must fit, a Secure cookie stays off plain http, and a redirect to
        // another site carries none.
        let all = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        for (name, value) in HTTPCookie.requestHeaderFields(with: CookieMatch.cookies(all, for: url)) { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(webView.customUserAgent, forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, _) = try? await session.data(for: request, delegate: PDFFetchGuard(first: url, cookies: all)), Self.looksLikePDF(data) else { return nil }
        return data
    }

    private static func looksLikePDF(_ data: Data) -> Bool { data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil }

    private static func pdfName(_ url: URL, _ title: String) -> String {
        var name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        if name.isEmpty || name == "/" { name = title }
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if name.isEmpty { name = "Document" }
        return name.lowercased().hasSuffix(".pdf") ? name : name + ".pdf"
    }

    /// Opens the editor over this tab's PDF.
    func editPDF() {
        guard isPDF, pdf == nil, !pdfOpening, let url else { return }
        pdfOpening = true
        Task { @MainActor in
            defer { pdfOpening = false }
            guard let data = await pdfData(from: url), self.url == url,
                  let model = PDFEditorModel(data: data, file: url.isFileURL ? url : nil, source: url, name: Self.pdfName(url, title)) else {
                AppModel.shared.toast("Kea could not open this PDF in the editor.")
                return
            }
            model.onClose = { [weak self] in self?.pdf = nil }
            pdf = model
        }
    }

    /// ⇧⌘E: open the editor, or close it.
    func togglePDFEditor() {
        if let pdf { pdf.close() } else if isPDF { editPDF() } else { AppModel.shared.toast("This page is not a PDF.") }
    }

    /// WebKit told Kea what kind of file the page is.
    func pageKindKnown(_ response: URLResponse) {
        pdfComing = (response.mimeType ?? "").lowercased() == "application/pdf" ? response.url : nil
    }

    /// A new page took over the tab.
    func pageKindCommitted() {
        let now = webView.url
        isPDF = pdfComing != nil && pdfComing == now
        pdfComing = nil
        if let pdf, pdf.source != now { self.pdf = nil }
    }

    /// The page finished loading: a PDF from your own disk goes straight into the editor.
    func pageKindFinished() {
        guard let url else { return }
        if !isPDF, url.pathExtension.lowercased() == "pdf" {
            // A page that came back from WebKit's memory has no fresh answer about its kind.
            Task { @MainActor [weak self] in
                let kind = try? await self?.webView.evaluateJavaScript("document.contentType") as? String
                guard let self, self.url == url, kind == "application/pdf" else { return }
                self.isPDF = true
                if url.isFileURL, PDFEditorPlugin.on { self.editPDF() }
            }
            return
        }
        if isPDF, url.isFileURL, pdf == nil, PDFEditorPlugin.on { editPDF() }
    }
}

final class PDFEditorPlugin: NativePlugin {
    /// True while the plugin is switched on in Settings.
    @MainActor static var on: Bool {
        AppModel.shared.host.registry.panels(.pageLayer).contains { $0.1.content == .native("pdf-editor") }
    }

    func activate(_ ctx: PluginContext) {
        ctx.add(.pageLayer, "editor", .panel(.init(title: "PDF Editor", content: .native("pdf-editor"))))
        ctx.add(.command, "edit", order: 26, .command(.init(title: "Edit PDF", symbol: "pencil.and.outline", shortcut: "shift+cmd+e") {
            AppModel.shared.browser.tab?.togglePDFEditor()
        }))
        ctx.onUnload {
            for desk in AppModel.shared.desks { for tab in desk.tabs where tab.pdf?.hasChanges == false { tab.pdf = nil } }
        }
    }

    /// File › Open File…: a PDF or a web page from this Mac, in a new tab.
    @MainActor static func openFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Choose a file to open in Kea. A PDF opens in the editor."
        guard panel.runModal() == .OK else { return }
        FileDrop.open(panel.urls, in: AppModel.shared.browser)
    }

    /// Every tab whose PDF has changes that were not saved.
    @MainActor static var unsaved: [WebTab] {
        AppModel.shared.desks.flatMap { $0.tabs }.filter { $0.pdf?.hasChanges == true }
    }
}
