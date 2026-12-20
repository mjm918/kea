import AppKit
import KeaCore
import Security

/// Keeps Kea up to date from its GitHub releases, like Somme and Wren do.
///
/// It checks a little after start and then every six hours. With "Install updates by themselves" on (the default),
/// a new version is downloaded in the background, checked, and put in place when you quit. "Restart to Update"
/// does it at once. Kea only takes a download signed by the same Developer ID as the running copy, so a
/// tampered or look-alike app is refused, and the Keychain keeps trusting the new copy.
@MainActor @Observable
final class Updater {
    static let shared = Updater()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(ReleaseInfo)
        case downloading(ReleaseInfo, Double)
        case ready(ReleaseInfo, URL)
        case installing
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var working = false

    /// Where releases are read from. KEA_UPDATE_URL points a test copy at a local stand-in.
    private var feed: URL {
        if let custom = ProcessInfo.processInfo.environment["KEA_UPDATE_URL"], let url = URL(string: custom) { return url }
        return URL(string: "https://api.github.com/repos/mjm918/kea/releases/latest")!
    }

    /// Release builds made by the release workflow say so in Info.plist. Copies built on this Mac leave updates off,
    /// so a build being worked on is never replaced by a release.
    var enabled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "KeaUpdates") as? String == "on"
            || ProcessInfo.processInfo.environment["KEA_UPDATE_URL"] != nil
    }

    var version: String { AppInfo.version }

    var lastChecked: Date? {
        let seconds = AppModel.shared.settings.lastUpdateCheck
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    // MARK: Checking

    func start() {
        guard enabled, timer == nil else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(20))
            await check(manual: false)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.check(manual: false) }
        }
    }

    /// Asks GitHub for the newest release. A manual check always answers, in a window.
    func check(manual: Bool) async {
        guard enabled else {
            if manual {
                UpdateAlerts.show("Updates are off in this copy",
                                  "This Kea was built on this Mac. Copies installed from the Kea download page update themselves.")
            }
            return
        }
        if case .ready(let info, _) = phase {
            if manual { UpdateAlerts.ready(info) }
            return
        }
        guard !working else { return }
        working = true
        defer { working = false }
        phase = .checking
        do {
            var request = URLRequest(url: feed, timeoutInterval: 30)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Kea/\(version)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw ReleaseError(http.statusCode == 404 ? "There is no Kea release yet." : "GitHub answered \(http.statusCode).")
            }
            let info = try ReleaseInfo.parse(data)
            AppModel.shared.settings.lastUpdateCheck = Date().timeIntervalSince1970
            AppModel.shared.save()
            guard ReleaseInfo.isNewer(info.version, than: version) else {
                phase = .upToDate
                if manual { UpdateAlerts.show("You’re up to date", "Kea \(version) is the newest version.") }
                return
            }
            phase = .available(info)
            if manual {
                if UpdateAlerts.offer(info) { working = false; await install(info, restart: true) }
            } else if AppModel.shared.settings.autoUpdate {
                working = false
                await download(info)
            }
        } catch {
            phase = .failed(error.localizedDescription)
            if manual { UpdateAlerts.show("Kea couldn’t check for updates", error.localizedDescription) }
        }
    }

    // MARK: Downloading

    /// Downloads, unpacks and checks a release. Ends ready to put in place, or failed.
    @discardableResult
    func download(_ info: ReleaseInfo) async -> URL? {
        guard !working else { return nil }
        if let reason = cannotInstallHere {
            phase = .failed(reason)
            return nil
        }
        guard let zip = info.zip else {
            phase = .failed("Kea \(info.version) has no file this copy can install. Get it from the download page.")
            return nil
        }
        working = true
        defer { working = false }
        phase = .downloading(info, 0)
        let folder = AppModel.shared.supportDir.appendingPathComponent("Updates", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        let place = folder.appendingPathComponent(info.version, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let file = place.appendingPathComponent("Kea.zip")
            try await fetch(zip, to: file) { [weak self] share in self?.phase = .downloading(info, share) }
            let unpacked = place.appendingPathComponent("app", isDirectory: true)
            try await Self.run("/usr/bin/ditto", ["-x", "-k", file.path, unpacked.path])
            try? FileManager.default.removeItem(at: file)
            let app = unpacked.appendingPathComponent("Kea.app")
            try Self.verify(app, version: info.version)
            phase = .ready(info, app)
            AppModel.shared.toast(AppModel.shared.settings.autoUpdate
                                  ? "Kea \(info.version) is ready. It goes in place when you quit."
                                  : "Kea \(info.version) is ready to install.")
            return app
        } catch {
            try? FileManager.default.removeItem(at: folder)
            phase = .failed(error.localizedDescription)
            return nil
        }
    }

    private func fetch(_ url: URL, to file: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("Kea/\(version)", forHTTPHeaderField: "User-Agent")
        let box = TaskBox()
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                if let share = box.task?.progress.fractionCompleted { progress(share) }
            }
        }
        defer { watcher.cancel() }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let task = URLSession.shared.downloadTask(with: request) { temp, response, error in
                if let error { done.resume(throwing: error); return }
                guard let temp, let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    done.resume(throwing: ReleaseError("The download did not start (\((response as? HTTPURLResponse)?.statusCode ?? 0)).")); return
                }
                do {
                    // Releases are tens of megabytes. Anything far bigger is not Kea.
                    let size = (try FileManager.default.attributesOfItem(atPath: temp.path)[.size] as? Int) ?? 0
                    guard size < 1_000_000_000 else { throw ReleaseError("The download is far bigger than Kea.") }
                    try? FileManager.default.removeItem(at: file)
                    try FileManager.default.moveItem(at: temp, to: file)
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
            box.task = task
            task.resume()
        }
        progress(1)
    }

    // MARK: Checking the download

    /// The new app must be Kea, of the version the release names, signed by the same Developer ID as this copy.
    nonisolated static func verify(_ app: URL, version: String) throws {
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == AppInfo.bundleID else {
            throw ReleaseError("The download is not Kea.")
        }
        guard bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else {
            throw ReleaseError("The download is not Kea \(version).")
        }
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me else { throw ReleaseError("Kea could not read its own signature.") }
        var info: CFDictionary?
        var staticMe: SecStaticCode?
        guard SecCodeCopyStaticCode(me, [], &staticMe) == errSecSuccess, let staticMe,
              SecCodeCopySigningInformation(staticMe, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String != nil else {
            throw ReleaseError("This copy of Kea has no Developer ID signature, so it can’t check an update. Install Kea from its download page.")
        }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticMe, [], &requirement) == errSecSuccess, let requirement else {
            throw ReleaseError("Kea could not read its own signature.")
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw ReleaseError("The download has no signature.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        var problem: Unmanaged<CFError>?
        guard SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &problem) == errSecSuccess else {
            _ = problem?.takeRetainedValue()
            throw ReleaseError("The download isn’t signed by Kea’s developer, so Kea won’t install it.")
        }
    }

    /// Why this copy can't replace itself, if it can't: run from the disk image, from a folder macOS moved it to
    /// on first open, or from a folder you can't write to.
    var cannotInstallHere: String? {
        let app = Bundle.main.bundleURL
        if app.path.hasPrefix("/Volumes/") { return "Kea is running from its disk image. Drag it to Applications first." }
        if app.path.contains("/AppTranslocation/") { return "Move Kea to Applications, then open it again, so it can update itself." }
        if !FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) {
            return "Kea can’t write to \(app.deletingLastPathComponent().path), so it can’t update itself there."
        }
        return nil
    }

    // MARK: Putting it in place

    /// Downloads if needed, then swaps the app and opens the new one.
    func install(_ info: ReleaseInfo, restart: Bool) async {
        var app: URL?
        if case .ready(let ready, let place) = phase, ready.version == info.version { app = place }
        if app == nil { app = await download(info) }
        guard let app else {
            if case .failed(let reason) = phase { UpdateAlerts.show("Kea couldn’t update", reason) }
            return
        }
        guard restart else { return }
        if launchSwap(app, reopen: true) {
            phase = .installing
            NSApp.terminate(nil)
        }
    }

    func restartToUpdate() {
        guard case .ready(_, let app) = phase else { return }
        if launchSwap(app, reopen: true) {
            phase = .installing
            NSApp.terminate(nil)
        }
    }

    /// Called as Kea quits: a downloaded update goes in place, and Kea stays closed.
    func installOnQuit() {
        guard case .ready(_, let app) = phase, AppModel.shared.settings.autoUpdate else { return }
        if launchSwap(app, reopen: false) { phase = .installing }
    }

    /// Starts a small script that waits for Kea to close, moves the new app in, and opens it if asked.
    /// If the move fails, the old app goes back.
    private func launchSwap(_ new: URL, reopen: Bool) -> Bool {
        let old = Bundle.main.bundleURL
        let script = """
        pid="$1"; old="$2"; new="$3"; reopen="$4"
        for _ in $(seq 1 600); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
        backup="$old.updating-$$"
        mv "$old" "$backup" || exit 1
        if mv "$new" "$old" 2>/dev/null || ditto "$new" "$old"; then
          rm -rf "$backup"
        else
          rm -rf "$old"; mv "$backup" "$old"
        fi
        xattr -dr com.apple.quarantine "$old" 2>/dev/null
        rm -rf "$(dirname "$(dirname "$new")")"
        if [ "$reopen" = 1 ]; then
          # A copy run with its own folder (KEA_HOME) opens again with it.
          if [ -n "${KEA_HOME:-}" ]; then "$old/Contents/MacOS/Kea" >/dev/null 2>&1 & else open "$old"; fi
        fi
        exit 0
        """
        let arguments = ["/bin/bash", "-c", script, "kea-update", String(ProcessInfo.processInfo.processIdentifier),
                         old.path, new.path, reopen ? "1" : "0"]
        if let problem = Detached.spawn(arguments) {
            phase = .failed("Kea couldn’t start the update: \(problem)")
            return false
        }
        return true
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String]) async throws {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 { throw ReleaseError("Kea couldn’t unpack the download.") }
        }.value
    }
}

/// Holds a download task so its progress can be read while it runs.
private final class TaskBox: @unchecked Sendable {
    var task: URLSessionDownloadTask?
}

/// Starts a program in its own process group with no input or output, so it keeps running after Kea quits.
enum Detached {
    /// Nil when it started, else why not.
    static func spawn(_ arguments: [String]) -> String? {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attributes, 0)
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        for fd: Int32 in [0, 1, 2] {
            posix_spawn_file_actions_addopen(&files, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0)
        }
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, arguments[0], &files, &attributes, &argv, environ)
        return result == 0 ? nil : String(cString: strerror(result))
    }
}

/// The windows a manual check answers with.
@MainActor enum UpdateAlerts {
    static func show(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Asks to install a new version now. True means yes.
    static func offer(_ info: ReleaseInfo) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Kea \(info.version) is out"
        alert.informativeText = "You have \(AppInfo.version)." + notes(info)
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func ready(_ info: ReleaseInfo) {
        let alert = NSAlert()
        alert.messageText = "Kea \(info.version) is ready"
        alert.informativeText = "It goes in place when you quit, or now if you restart." + notes(info)
        alert.addButton(withTitle: "Restart to Update")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn { Updater.shared.restartToUpdate() }
    }

    private static func notes(_ info: ReleaseInfo) -> String {
        let text = info.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        return "\n\n" + (text.count > 700 ? String(text.prefix(700)) + "…" : text)
    }
}
