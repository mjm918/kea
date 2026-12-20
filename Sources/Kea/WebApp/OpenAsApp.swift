import AppKit
import CoreServices
import KeaCore
import SwiftUI

/// Open as App: makes a site its own Mac app, with a Dock icon, a window and logins of its own.
/// The app is a copy of Kea that starts in web-app mode. It lives in ~/Applications/Kea Apps.
final class OpenAsAppPlugin: NativePlugin {
    func activate(_ ctx: PluginContext) {
        let app = AppModel.shared
        let start = { Task { @MainActor in await OpenAsAppModel.shared.begin() } }
        ctx.add(.command, "make", order: 70, .command(.init(title: "Open This Site as an App…", subtitle: "Its own window and Dock icon", symbol: "app.badge") { _ = start() }))
        ctx.add(.contextMenuItem, "menu", order: 70, .command(.init(title: "Open This Site as an App…", symbol: "app.badge") { _ = start() }))
        ctx.onUnload { app.browser.makingApp = false }
        Task.detached(priority: .background) { await WebApps.refresh() }
    }
}

struct MadeApp: Identifiable, Equatable {
    var id: String
    var name: String
    var url: String
    var path: URL
    var bundleID: String
}

enum WebAppError: LocalizedError {
    case failed(String)
    var errorDescription: String? { if case .failed(let why) = self { return why }; return nil }
}

/// Makes, lists, updates and removes the apps.
enum WebApps {
    static let infoKey = "KeaWebAppURL"
    static let executable = "WebApp"

    static var folder: URL {
        // Test copies keep their apps apart from the real ones.
        let env = ProcessInfo.processInfo.environment
        if env["KEA_UI_TEST"] == "1" {
            let home = env["KEA_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
            return home.appendingPathComponent("Apps", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Kea Apps", isDirectory: true)
    }

    static func list() -> [MadeApp] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == "app" }.compactMap { path in
            guard let info = NSDictionary(contentsOf: path.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
                  let url = info[infoKey] as? String else { return nil }
            return MadeApp(id: info["KeaWebAppID"] as? String ?? path.lastPathComponent, name: info["CFBundleName"] as? String ?? path.deletingPathExtension().lastPathComponent,
                           url: url, path: path, bundleID: info["CFBundleIdentifier"] as? String ?? "")
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Builds the app next to the others and returns where it is.
    static func make(name: String, url: URL, icon: NSImage) throws -> URL {
        let fm = FileManager.default
        guard let kea = Bundle.main.executableURL else { throw WebAppError.failed("Kea can't find itself.") }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let clean = name.replacingOccurrences(of: #"[/:\\]"#, with: "-", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        var target = folder.appendingPathComponent((clean.isEmpty ? "Web App" : clean) + ".app")
        var n = 2
        while fm.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(clean) \(n).app")
            n += 1
        }
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        // Built under a hidden name, then moved, so a half-made app never shows.
        let building = folder.appendingPathComponent(".building-\(id).app")
        defer { try? fm.removeItem(at: building) }
        let contents = building.appendingPathComponent("Contents")
        try fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        // On APFS this copy shares the disk space with Kea until one of them changes.
        try fm.copyItem(at: kea, to: contents.appendingPathComponent("MacOS/\(executable)"))
        let info: [String: Any] = [
            "CFBundleName": String(name.prefix(40)),
            "CFBundleDisplayName": name,
            "CFBundleIdentifier": "app.kea.webapp.\(id)",
            "CFBundleExecutable": executable,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": AppInfo.version,
            "CFBundleVersion": "1",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleIconFile": "AppIcon",
            "LSMinimumSystemVersion": "26.0",
            "LSApplicationCategoryType": "public.app-category.productivity",
            "NSPrincipalClass": "NSApplication",
            "NSHighResolutionCapable": true,
            "NSAppTransportSecurity": ["NSAllowsArbitraryLoadsInWebContent": true],
            "NSCameraUsageDescription": "\(name) wants to use the camera.",
            "NSMicrophoneUsageDescription": "\(name) wants to use the microphone.",
            infoKey: url.absoluteString,
            "KeaWebAppID": id,
            "KeaAppPath": Bundle.main.bundlePath,
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        try writeIcns(icon, to: contents.appendingPathComponent("Resources/AppIcon.icns"))
        try sign(building)
        try fm.moveItem(at: building, to: target)
        LSRegisterURL(target as CFURL, true)
        return target
    }

    /// After Kea changes, each app gets the new copy, so fixes reach them too. Running apps wait for next time.
    static func refresh() async {
        guard let kea = Bundle.main.executableURL,
              let size = (try? FileManager.default.attributesOfItem(atPath: kea.path))?[.size] as? Int else { return }
        for app in list() {
            let binary = app.path.appendingPathComponent("Contents/MacOS/\(executable)")
            let theirs = (try? FileManager.default.attributesOfItem(atPath: binary.path))?[.size] as? Int
            let running = await MainActor.run { !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty }
            guard theirs != size, !running else { continue }
            let fresh = binary.appendingPathExtension("new")
            try? FileManager.default.removeItem(at: fresh)
            guard (try? FileManager.default.copyItem(at: kea, to: fresh)) != nil else { continue }
            _ = try? FileManager.default.replaceItemAt(binary, withItemAt: fresh)
            try? sign(app.path)
        }
    }

    /// Moves the app to the Bin and deletes its sign-ins, cookies and caches.
    static func remove(_ app: MadeApp) {
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID) { running.terminate() }
        NSWorkspace.shared.recycle([app.path])
        guard app.bundleID.hasPrefix("app.kea.webapp.") else { return }
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        UserDefaults.standard.removePersistentDomain(forName: app.bundleID)
        for place in ["WebKit/\(app.bundleID)", "Caches/\(app.bundleID)", "HTTPStorages/\(app.bundleID)", "HTTPStorages/\(app.bundleID).binarycookies",
                      "Preferences/\(app.bundleID).plist", "Saved Application State/\(app.bundleID).savedState"] {
            try? FileManager.default.removeItem(at: library.appendingPathComponent(place))
        }
    }

    private static func sign(_ app: URL) throws {
        let clear = Process()
        clear.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        clear.arguments = ["-cr", app.path]
        try? clear.run()
        clear.waitUntilExit()
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", app.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        guard sign.terminationStatus == 0 else { throw WebAppError.failed("The Mac would not sign the new app.") }
    }

    private static func writeIcns(_ image: NSImage, to file: URL) throws {
        let fm = FileManager.default
        let set = fm.temporaryDirectory.appendingPathComponent("kea-\(UUID().uuidString).iconset")
        try fm.createDirectory(at: set, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: set) }
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = size * scale
                guard let png = image.pngData(pixels: px) else { continue }
                try png.write(to: set.appendingPathComponent(scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"))
            }
        }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        tool.arguments = ["-c", "icns", set.path, "-o", file.path]
        try tool.run()
        tool.waitUntilExit()
        guard tool.terminationStatus == 0 else { throw WebAppError.failed("Couldn't make the app's icon.") }
    }
}

/// The app icon: the site's own big icon in Apple's rounded square, or its small icon on white.
@MainActor enum AppIconMaker {
    /// The biggest icon the page offers: its web app manifest, then Apple touch icons, then the others.
    static let findIcons = #"""
    const out = [];
    const size = s => Math.max(0, ...String(s || '').split(/\s+/).map(v => parseInt(v, 10) || 0));
    try {
      const m = document.querySelector('link[rel="manifest"]');
      if (m) {
        const r = await fetch(m.href, {credentials: 'include'});
        const j = await r.json();
        for (const i of (j.icons || [])) out.push({href: new URL(i.src, m.href).href, size: size(i.sizes), kind: 'manifest', purpose: i.purpose || ''});
      }
    } catch (e) {}
    for (const l of document.querySelectorAll('link[rel~="apple-touch-icon"], link[rel~="apple-touch-icon-precomposed"]'))
      out.push({href: l.href, size: size(l.sizes && l.sizes.value) || 180, kind: 'touch', purpose: ''});
    for (const l of document.querySelectorAll('link[rel~="icon"]'))
      out.push({href: l.href, size: size(l.sizes && l.sizes.value) || (/\.svg/.test(l.href) ? 512 : 32), kind: 'icon', purpose: ''});
    return out;
    """#

    static func icon(for tab: WebTab) async -> NSImage {
        let found = await tab.webView.run(findIcons, world: .page).arrayValue ?? []
        let candidates = found.compactMap { item -> (url: URL, size: Int, rank: Int)? in
            guard let href = item["href"]?.stringValue, let url = URL(string: href) else { return nil }
            let kind = item["kind"]?.stringValue ?? ""
            let maskable = (item["purpose"]?.stringValue ?? "").contains("maskable")
            let rank = (kind == "touch" ? 3 : kind == "manifest" ? (maskable ? 1 : 2) : 0)
            return (url, item["size"]?.intValue ?? 0, rank)
        }
        .sorted { ($0.size >= 120 ? 1 : 0, $0.rank, $0.size) > ($1.size >= 120 ? 1 : 0, $1.rank, $1.size) }
        for candidate in candidates.prefix(6) {
            guard let (data, response) = try? await URLSession.shared.data(from: candidate.url),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                  let image = NSImage(data: data), image.isValid else { continue }
            let pixels = image.representations.map(\.pixelsWide).max() ?? Int(image.size.width)
            guard pixels >= 64 || candidate.url.pathExtension == "svg" else { continue }
            let fill = pixels >= 120 && !hasClearCorners(image)
            return compose(image, fill: fill)
        }
        if let small = tab.favicon { return compose(small, fill: false) }
        return letter(tab.title.isEmpty ? (tab.url?.host() ?? "K") : tab.title)
    }

    /// 1024 square, with the body in Apple's grid: 824 wide, 100 in from each side.
    static func compose(_ image: NSImage, fill: Bool) -> NSImage {
        NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { _ in
            let body = NSRect(x: 100, y: 100, width: 824, height: 824)
            let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
            NSGraphicsContext.current?.imageInterpolation = .high
            if fill {
                shape.addClip()
                image.draw(in: body)
            } else {
                NSColor.white.setFill()
                shape.fill()
                shape.addClip()
                let side: CGFloat = 520
                image.draw(in: NSRect(x: 512 - side / 2, y: 512 - side / 2, width: side, height: side))
            }
            NSColor.black.withAlphaComponent(0.08).setStroke()
            shape.lineWidth = 2
            shape.stroke()
            return true
        }
    }

    static func letter(_ name: String) -> NSImage {
        NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { _ in
            let body = NSRect(x: 100, y: 100, width: 824, height: 824)
            let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
            NSGradient(colors: [NSColor.systemBlue, NSColor.systemIndigo])?.draw(in: shape, angle: -90)
            let mark = String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased() as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 460, weight: .semibold), .foregroundColor: NSColor.white]
            let size = mark.size(withAttributes: attrs)
            mark.draw(at: NSPoint(x: 512 - size.width / 2, y: 512 - size.height / 2), withAttributes: attrs)
            return true
        }
    }

    /// Icons with see-through corners are drawn on white; full squares fill the shape.
    private static func hasClearCorners(_ image: NSImage) -> Bool {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
        let rep = NSBitmapImageRep(cgImage: cg)
        let w = rep.pixelsWide, h = rep.pixelsHigh
        guard w > 4, h > 4 else { return false }
        let corners = [(1, 1), (w - 2, 1), (1, h - 2), (w - 2, h - 2)]
        return corners.contains { (rep.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 1) < 0.5 }
    }
}

extension NSImage {
    func pngData(pixels: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: pixels, height: pixels)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}

@MainActor @Observable final class OpenAsAppModel {
    static let shared = OpenAsAppModel()
    var name = ""
    var url: URL?
    var icon: NSImage?
    var making = false
    var problem: String?

    private var app: AppModel { AppModel.shared }

    func begin() async {
        guard let tab = app.browser.tab, let url = tab.url, ["http", "https"].contains(url.scheme ?? ""), !tab.isStartPage else {
            app.toast("Open a website first")
            return
        }
        self.url = url
        name = Self.suggestedName(title: tab.title, host: url.host() ?? "")
        icon = nil
        problem = nil
        app.browser.makingApp = true
        icon = await AppIconMaker.icon(for: tab)
    }

    /// "Inbox (3) - Gmail" → "Gmail"; else the host without www.
    static func suggestedName(title: String, host: String) -> String {
        let parts = title.components(separatedBy: CharacterSet(charactersIn: "|–—-·:")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let last = parts.last, parts.count > 1, last.count <= 24 { return last }
        if let only = parts.first, parts.count == 1, only.count <= 24 { return only }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let first = bare.split(separator: ".").first.map(String.init) ?? bare
        return first.prefix(1).uppercased() + first.dropFirst()
    }

    func make() {
        guard let url, !making else { return }
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        making = true
        problem = nil
        let icon = icon ?? AppIconMaker.letter(name)
        Task {
            defer { making = false }
            do {
                let made = try WebApps.make(name: name, url: url, icon: icon)
                app.browser.makingApp = false
                app.toast("\(name) is ready. To keep it, right-click its Dock icon › Options › Keep in Dock.")
                if ProcessInfo.processInfo.environment["KEA_UI_TEST"] != "1" {
                    NSWorkspace.shared.openApplication(at: made, configuration: NSWorkspace.OpenConfiguration())
                }
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

struct OpenAsAppSheet: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var model = OpenAsAppModel.shared
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(spacing: 16) {
            Group {
                if let icon = model.icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 112, height: 112)
            VStack(spacing: 4) {
                Text("Open as App").font(.system(size: 18, weight: .semibold))
                if let url = model.url {
                    Text(verbatim: url.host() ?? url.absoluteString).font(.callout).foregroundStyle(theme.ink.opacity(0.55))
                }
            }
            TextField("Name", text: $model.name)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .multilineTextAlignment(.center)
                .frame(width: 260)
                .onSubmit { model.make() }
            Text("It gets its own window and Dock icon, and keeps its own sign-in. Links to other sites open in Kea. Ads stay blocked.")
                .font(.callout).foregroundStyle(theme.ink.opacity(0.6))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 320)
            if let problem = model.problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
            HStack(spacing: 10) {
                Button("Cancel") { browser.makingApp = false }
                    .buttonStyle(BarButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button {
                    model.make()
                } label: {
                    if model.making { ProgressView().controlSize(.small).frame(width: 80) } else { Text("Make App") }
                }
                    .buttonStyle(BarButtonStyle(main: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.name.trimmingCharacters(in: .whitespaces).isEmpty || model.making)
            }
            .padding(.top, 4)
        }
        .foregroundStyle(theme.ink)
        .padding(28)
        .frame(width: 400)
        .glassBehind(.regular, in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
    }
}

/// Settings › General: the apps made so far.
struct MadeAppsList: View {
    @State private var apps: [MadeApp] = []

    var body: some View {
        Section {
            if apps.isEmpty {
                Text("None yet. Open a site, then choose Open This Site as an App from the command bar or by right-clicking the page.")
                    .foregroundStyle(.secondary)
            }
            ForEach(apps) { made in
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: made.path.path)).resizable().frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(made.name)
                        Text(verbatim: URL(string: made.url)?.host() ?? made.url).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open") { NSWorkspace.shared.openApplication(at: made.path, configuration: NSWorkspace.OpenConfiguration()) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([made.path]) }
                    Button("Remove") {
                        WebApps.remove(made)
                        apps.removeAll { $0.id == made.id }
                    }
                }
            }
        } header: {
            Text("Sites as apps")
        } footer: {
            Text("Kept in your Applications folder, under Kea Apps. Removing one moves it to the Bin; its sign-ins go with it.")
        }
        .onAppear { apps = WebApps.list() }
    }
}
