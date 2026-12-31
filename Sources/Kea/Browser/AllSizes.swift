import AppKit
import KeaCore
import SwiftUI
import WebKit

/// All Sizes: the page as a phone, a tablet and a desktop see it, side by side. They scroll together,
/// and a link clicked in one opens in all three.
struct DeviceSize: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var symbol: String
    var width: CGFloat
    var height: CGFloat
    /// Phones get a phone's user agent, so sites send their phone page. iPads ask for the desktop page.
    var phone: Bool

    static let all: [DeviceSize] = [
        DeviceSize(name: "Phone", symbol: "iphone", width: 390, height: 844, phone: true),
        DeviceSize(name: "Tablet", symbol: "ipad", width: 820, height: 1180, phone: false),
        DeviceSize(name: "Desktop", symbol: "desktopcomputer", width: 1440, height: 900, phone: false),
    ]
}

extension BrowserModel {
    func showAllSizes() {
        guard let tab, let url = tab.url, !tab.isStartPage else { AppModel.shared.toast("Open a page first"); return }
        withAnimation(.snappy) { allSizes = AllSizesModel(url: url, desk: desk) }
    }
}

@MainActor final class AllSizesModel: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let url: URL
    private(set) var views: [String: WKWebView] = [:]
    var together = true

    init(url: URL, desk: Desk) {
        self.url = url
        super.init()
        for size in DeviceSize.all {
            let config = WebTab.makeConfiguration(desk: desk)
            for list in AppModel.shared.adBlocker.rules(forHost: url.host) { config.userContentController.add(list) }
            config.userContentController.add(self, contentWorld: PageWorld.kea, name: "sizes")
            config.userContentController.addUserScript(WKUserScript(source: Self.scrollScript.replacingOccurrences(of: "NAME", with: size.name),
                                                                    injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: PageWorld.kea))
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: size.width, height: size.height), configuration: config)
            if size.phone {
                view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
            }
            view.navigationDelegate = self
            PageScheme.follow(view)
            view.underPageBackgroundColor = .clear
            views[size.name] = view
            view.load(URLRequest(url: url))
        }
    }

    func close() {
        for view in views.values {
            view.stopLoading()
            view.configuration.userContentController.removeAllScriptMessageHandlers()
        }
        views = [:]
    }

    func reload() { views.values.forEach { $0.reload() } }

    /// One view scrolled: move the others to the same place, by how far down the page it is.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard together, let body = message.body as? [String: Any], let from = body["from"] as? String,
              let fraction = body["f"] as? Double else { return }
        for (name, view) in views where name != from {
            view.callAsyncJavaScript("S().quiet = Date.now(); scrollTo(0, f * Math.max(0, document.documentElement.scrollHeight - innerHeight));",
                                     arguments: ["f": fraction], in: nil, in: PageWorld.kea, completionHandler: nil)
        }
    }

    /// A link clicked in one view opens in all of them.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if together, action.navigationType == .linkActivated, action.targetFrame?.isMainFrame ?? true, let url = action.request.url {
            for view in views.values where view !== webView { view.load(URLRequest(url: url)) }
        }
        if action.targetFrame == nil, let url = action.request.url {
            webView.load(URLRequest(url: url))
            return .cancel
        }
        return .allow
    }

    private static let scrollScript = #"""
    window.S = function () { return window.__keaSizes || (window.__keaSizes = { quiet: 0 }); };
    let waiting = false;
    addEventListener('scroll', function () {
      if (Date.now() - S().quiet < 250 || waiting) return;
      waiting = true;
      requestAnimationFrame(function () {
        waiting = false;
        const room = document.documentElement.scrollHeight - innerHeight;
        webkit.messageHandlers.sizes.postMessage({ from: 'NAME', f: room > 0 ? scrollY / room : 0 });
      });
    }, { passive: true });
    """#
}

/// The three views, scaled to fit the window, each with its name and size.
struct AllSizesSheet: View {
    @Environment(\.browser) private var browser
    let model: AllSizesModel
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @State private var together = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("All Sizes").font(.system(size: 18, weight: .semibold))
                    Text(model.url.host() ?? model.url.absoluteString).font(.callout).foregroundStyle(theme.ink.opacity(0.6))
                }
                Spacer()
                Toggle("Scroll and Click Together", isOn: $together)
                    .toggleStyle(.checkbox)
                    .onChange(of: together) { model.together = together }
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold)) }
                    .buttonStyle(IconButtonStyle(tint: theme.ink)).help("Reload All (⌘R)")
                    .keyboardShortcut("r", modifiers: .command)
                Button("Done") { browser.closeAllSizes() }
                    .buttonStyle(BarButtonStyle(main: true))
                    .keyboardShortcut(.cancelAction)
            }
            GeometryReader { geo in
                let gap: CGFloat = 20, label: CGFloat = 26
                let sizes = DeviceSize.all
                let byWidth = (geo.size.width - gap * CGFloat(sizes.count - 1)) / sizes.reduce(0) { $0 + $1.width }
                let byHeight = (geo.size.height - label) / (sizes.map(\.height).max() ?? 1)
                let scale = max(0.15, min(byWidth, byHeight, 1))
                HStack(alignment: .top, spacing: gap) {
                    ForEach(sizes) { size in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: size.symbol)
                                Text(size.name).fontWeight(.semibold)
                                Text(verbatim: "\(Int(size.width)) × \(Int(size.height))").foregroundStyle(theme.ink.opacity(0.55)).monospacedDigit()
                            }
                            .font(.callout)
                            .frame(height: label - 8)
                            if let view = model.views[size.name] {
                                ScaledWebView(view: view, scale: scale)
                                    .frame(width: size.width * scale, height: size.height * scale)
                                    .clipShape(RoundedRectangle(cornerRadius: size.phone ? 18 : 10, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: size.phone ? 18 : 10, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                                    .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .foregroundStyle(theme.ink)
        .padding(22)
        .glassBehind(.regular, in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 40, y: 20)
        .padding(28)
    }
}

extension BrowserModel {
    func closeAllSizes() {
        allSizes?.close()
        withAnimation(.snappy) { allSizes = nil }
    }
}

/// A web view drawn smaller: its page zoom shrinks the page, so the page still lays out at full width.
private struct ScaledWebView: NSViewRepresentable {
    let view: WKWebView
    var scale: CGFloat

    func makeNSView(context: Context) -> WKWebView { view }

    func updateNSView(_ view: WKWebView, context: Context) {
        if abs(view.pageZoom - scale) > 0.001 { view.pageZoom = scale }
    }
}
