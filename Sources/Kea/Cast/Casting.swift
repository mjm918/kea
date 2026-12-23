import AppKit
import Foundation
import KeaCore
import Network
import WebKit

/// A TV (or a Chromecast) Kea can send a video to.
struct CastDevice: Codable, Identifiable, Equatable {
    /// The device's own id, from what it says about itself on the network.
    var id: String
    var name: String
    var model: String
    /// The name it goes by on the network. Kea finds it by this, so a new address from the router changes nothing.
    var service: String
    var domain: String
    /// Only for a device added by its address.
    var host: String?
    var port: Int
    var lastUsed: Date?

    var endpoint: NWEndpoint {
        if let host {
            return .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 8009)
        }
        return .service(name: service, type: CastFinder.type, domain: domain, interface: nil)
    }
}

/// Looks for TVs on the network (Bonjour). It runs only while something needs the list: macOS asks the
/// user once whether Kea may look, the first time.
@MainActor @Observable
final class CastFinder {
    static let shared = CastFinder()
    /// What Chromecasts and TVs with Google Cast built in call themselves.
    nonisolated static let type = "_googlecast._tcp"

    enum State: Equatable { case off, looking, denied, failed }

    private(set) var found: [CastDevice] = []
    private(set) var state: State = .off
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var users = 0

    /// Starts looking. Each start is matched by one stop.
    func start() {
        users += 1
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.type, domain: nil), using: NWParameters())
        browser.stateUpdateHandler = { [weak self] state in MainActor.assumeIsolated { self?.changed(state) } }
        browser.browseResultsChangedHandler = { [weak self] results, _ in MainActor.assumeIsolated { self?.took(results) } }
        self.browser = browser
        state = .looking
        browser.start(queue: .main)
    }

    func stop() {
        users = max(users - 1, 0)
        guard users == 0 else { return }
        browser?.cancel()
        browser = nil
        state = .off
        found = []
    }

    private func changed(_ new: NWBrowser.State) {
        switch new {
        case .ready:
            state = .looking
        case .waiting(let error):
            // -65570: the user said no when macOS asked whether Kea may find devices on the network.
            if case .dns(let code) = error, code == -65570 { state = .denied }
        case .failed:
            state = .failed
        default:
            break
        }
    }

    private func took(_ results: Set<NWBrowser.Result>) {
        var seen: [String: CastDevice] = [:]
        for result in results {
            guard case .service(let name, _, let domain, _) = result.endpoint else { continue }
            var facts: [String: String] = [:]
            if case .bonjour(let record) = result.metadata { facts = record.dictionary }
            let id = facts["id"] ?? name
            // A device on Wi-Fi and a cable shows twice: once is enough.
            guard seen[id] == nil else { continue }
            seen[id] = CastDevice(id: id, name: facts["fn"] ?? name, model: facts["md"] ?? "", service: name,
                                  domain: domain.isEmpty ? "local." : domain, host: nil, port: 8009, lastUsed: nil)
        }
        found = seen.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// A video on its way to a TV.
@MainActor @Observable
final class CastSession {
    enum State: Equatable { case starting, playing, paused, buffering }

    let device: CastDevice
    @ObservationIgnored weak var tab: WebTab?
    let tabID: String
    var title: String
    var state: State = .starting
    /// Where the video was at `stamp`. While it plays, `now()` counts on from there.
    private(set) var position: Double
    private(set) var stamp = Date()
    var duration: Double?
    var live = false
    var volume: Double?
    /// The TV took the video. From here the page's own copy stays paused.
    var started = false
    /// The TV says where the video is and takes pause, play and seek. Not yet known for a video the TV's own
    /// YouTube app plays, until that app says so.
    var hasRemote = true
    /// The video plays in the TV's own YouTube app. The TV fetches it; nothing of it comes through this Mac.
    @ObservationIgnored var youtube = false
    /// The app on the TV that plays it.
    @ObservationIgnored var appID = CastTalk.player
    /// Waits for the TV's YouTube app to say which screen it is.
    @ObservationIgnored var screen: CheckedContinuation<String, Error>?
    /// The TV's own door to its YouTube app, when the video went in that way, and the part that names the running app.
    @ObservationIgnored var door: URL?
    @ObservationIgnored var run = "run"
    /// The talk with the TV's YouTube app, for pause and play.
    @ObservationIgnored var lounge: Lounge?
    /// Pause and play can be said to the TV's YouTube app, though it does not say how far the video is.
    var canPause = false
    /// Kea opened the app through the TV's door, so Stop closes it again.
    @ObservationIgnored var opened = false

    struct Lounge {
        var pass: String
        var talk: YouTubeCast.Session
        /// The number of the next thing asked, and how many things were said so far.
        var request: Int
        var said: Int
    }

    @ObservationIgnored var link: CastLink?
    @ObservationIgnored var relay: CastRelay?
    @ObservationIgnored var app: CastReceiverStatus.App?
    @ObservationIgnored var media: Int?
    @ObservationIgnored var poll: Task<Void, Never>?
    @ObservationIgnored var awake: NSObjectProtocol?
    @ObservationIgnored var launch: CheckedContinuation<CastReceiverStatus.App, Error>?

    init(device: CastDevice, tab: WebTab, title: String, position: Double) {
        self.device = device
        self.tab = tab
        tabID = tab.id
        self.title = title
        self.position = position
    }

    func place(_ seconds: Double) {
        position = seconds
        stamp = Date()
    }

    /// Where the video is now.
    func now(_ date: Date = Date()) -> Double {
        let moved = state == .playing ? date.timeIntervalSince(stamp) : 0
        return max(0, min(position + moved, duration ?? .greatestFiniteMagnitude))
    }

    /// Lets go of the line, the relay and the Mac's stay-awake.
    func end() {
        poll?.cancel()
        poll = nil
        launch?.resume(throwing: CastProblem.unreachable)
        launch = nil
        screen?.resume(throwing: CastProblem.unreachable)
        screen = nil
        link?.onMessage = nil
        link?.onClosed = nil
        link?.close()
        link = nil
        relay?.stop()
        relay = nil
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
    }
}

enum CastProblem: Error { case locked, hidden, unreachable, refused, noYouTube, youtube, asleep }

/// Sending a page's video to a TV: the saved TVs, and the one cast that runs at a time.
@MainActor @Observable
final class Casting {
    static let shared = Casting()

    private(set) var devices: [CastDevice] = []
    private(set) var session: CastSession?
    /// The TV being checked before it is saved, and what went wrong with the last one tried.
    private(set) var adding: String?
    private(set) var addProblem: AddProblem?
    /// The tab to send once a TV is saved, when casting was asked for with none.
    @ObservationIgnored weak var waitingTab: WebTab?
    @ObservationIgnored private let file: URL

    struct AddProblem: Equatable { let id: String; let text: String }

    private init() {
        file = AppModel.shared.supportDir.appendingPathComponent("cast-devices.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([CastDevice].self, from: data) {
            devices = saved
        }
    }

    /// Saved TVs, the one used last first.
    var sorted: [CastDevice] {
        devices.sorted { ($0.lastUsed ?? .distantPast, $1.name) > ($1.lastUsed ?? .distantPast, $0.name) }
    }

    /// Where the tab's TV button sends.
    var preferred: CastDevice? { sorted.first }

    private func save() {
        guard let data = try? JSONEncoder().encode(devices) else { return }
        try? data.write(to: file, options: .atomic)
    }

    // MARK: Saved TVs

    /// Checks that the TV answers and can play what Kea sends, then keeps it.
    func add(_ device: CastDevice) async {
        guard adding == nil else { return }
        adding = device.id
        addProblem = nil
        defer { adding = nil }
        let link = CastLink(to: device.endpoint)
        do {
            try await link.open()
            let answer = try await link.ask(CastTalk.receiver, ["type": .string("GET_APP_AVAILABILITY"), "appId": .array([.string(CastTalk.player)])], wait: 6)
            link.close()
            guard answer["availability"]?[CastTalk.player]?.stringValue == "APP_AVAILABLE" else {
                addProblem = AddProblem(id: device.id, text: "It can’t play videos sent from Kea.")
                return
            }
        } catch {
            link.close()
            addProblem = AddProblem(id: device.id, text: "Kea could not reach it. Check that it is on.")
            return
        }
        devices.removeAll { $0.id == device.id }
        devices.append(device)
        save()
        if let tab = waitingTab {
            waitingTab = nil
            cast(tab, to: device)
        }
    }

    func remove(_ device: CastDevice) {
        if session?.device.id == device.id { Task { await stop() } }
        devices.removeAll { $0.id == device.id }
        save()
    }

    // MARK: Casting

    /// The tab's TV button, the menus and ⌃⌘T: sends the tab's video, or stops it when it is the one on the TV.
    func toggle(_ tab: WebTab?) {
        guard let tab else { return }
        if session?.tab === tab { Task { await stop() } } else { cast(tab) }
    }

    /// Sends the tab's video to a TV: the one given, else the one used last. With no TV saved yet, Settings
    /// opens to add one, and the video goes out as soon as it is saved.
    func cast(_ tab: WebTab, to device: CastDevice? = nil) {
        guard let device = device ?? preferred else {
            waitingTab = tab
            (NSApp.delegate as? AppDelegate)?.showSettings(pane: "casting")
            return
        }
        Task { await start(tab, on: device) }
    }

    private func start(_ tab: WebTab, on device: CastDevice) async {
        if session != nil { await stop() }
        // YouTube's player hides the video's address from everyone but YouTube. So the video is handed to the
        // TV's own YouTube app, the way a phone does it.
        if let id = YouTubeCast.videoID(of: tab.url) {
            await startYouTube(tab, video: id, on: device)
            return
        }
        var video: CastSource.Video
        switch await CastSource.find(in: tab) {
        case .video(let found): video = found
        case .none: AppModel.shared.toast("There is no video on this page to send."); return
        case .locked, .hidden:
            // Kea cannot fetch this video for the TV. The Mac's own AirPlay may still take it.
            AppModel.shared.toast("Kea can’t send this site’s video itself. Pick your TV under AirPlay.")
            await Devices.cast(tab)
            return
        }
        let new = CastSession(device: device, tab: tab, title: video.title, position: video.position)
        new.duration = video.duration
        session = new
        do {
            let stream = try await CastSource.prepare(&video, in: tab)
            try alive(new)
            new.live = video.live

            let link = CastLink(to: device.endpoint)
            new.link = link
            link.onMessage = { [weak self, weak new] message, json in
                if let new { self?.heard(message, json, in: new) }
            }
            link.onClosed = { [weak self, weak new] in
                guard let self, let new, self.session === new else { return }
                Task { await self.stop(saying: "The link to \(device.name) was lost.", tellTV: false) }
            }
            do { try await link.open() } catch { throw CastProblem.unreachable }
            try alive(new)

            // The relay answers the TV alone, so both ends of the line must be known.
            guard let mine = link.localHost, let theirs = link.remoteHost else { throw CastProblem.unreachable }
            let relay = try CastRelay(on: mine, allowing: theirs, page: video.page, deskID: tab.desk.id)
            new.relay = relay
            _ = try await relay.start()
            try alive(new)

            let app = try await launch(on: link, in: new)
            try alive(new)
            new.app = app
            link.send(CastTalk.connect(to: app.transport))
            let media = CastTalk.Media(address: relay.address(for: video.url), kind: stream?.kind ?? CastTalk.kind(of: video.url), live: video.live,
                                       title: video.title, site: video.site, picture: video.poster, mp4Pieces: stream?.mp4Pieces ?? false)
            let answer = try await link.ask(CastTalk.media, to: app.transport, CastTalk.load(media, at: video.position), wait: 30)
            try alive(new)
            // LOAD_FAILED, LOAD_CANCELLED or INVALID_REQUEST come back when the TV cannot play it.
            guard let status = CastMediaStatus(answer) else { throw CastProblem.refused }
            new.media = status.session
            new.started = true
            took(status, in: new)
            guard session === new else { return }

            // The TV has it: the page's own copy goes quiet, and the Mac stays awake to feed the TV.
            _ = await tab.webView.run(CastSource.pauseScript)
            new.awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated], reason: "Sending a video to a TV")
            new.poll = Task { [weak self, weak new] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled, let self, let new, self.session === new, let id = new.media else { return }
                    new.link?.tell(CastTalk.media, to: app.transport, ["type": .string("GET_STATUS"), "mediaSessionId": .number(Double(id))])
                }
            }
            if let index = devices.firstIndex(where: { $0.id == device.id }) {
                devices[index].lastUsed = Date()
                save()
            }
            AppModel.shared.toast("Playing on \(device.name)")
        } catch {
            // Stopped by hand while it was starting: nothing to say.
            guard session === new else { return }
            await stop(saying: Self.text(error as? CastProblem ?? .unreachable, device), tellTV: new.app != nil, keepPlace: false)
        }
    }

    // MARK: YouTube, in the TV's own app

    /// Asks YouTube without any of the user's cookies: it learns a video's id and nothing about who asks.
    private static let youTubeWeb: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static func askYouTube(_ url: URL, _ body: String, pass: String? = nil) async throws -> Data {
        var url = url
        #if DEBUG
        // Tests talk to a stand-in for YouTube on this Mac.
        if let standIn = ProcessInfo.processInfo.environment["KEA_TEST_YOUTUBE"], let base = URL(string: standIn),
           var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = base.scheme
            parts.host = base.host
            parts.port = base.port
            url = parts.url ?? url
        }
        #endif
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Origin")
        if let pass { request.setValue(pass, forHTTPHeaderField: "X-YouTube-LoungeId-Token") }
        guard let (data, response) = try? await youTubeWeb.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CastProblem.youtube
        }
        return data
    }

    /// Hands a YouTube video to the YouTube app on the TV, from where the page's own copy is.
    private func startYouTube(_ tab: WebTab, video id: String, on device: CastDevice) async {
        let page = await tab.webView.run(CastSource.youTubeScript)
        let title = page["title"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? tab.title
        let new = CastSession(device: device, tab: tab, title: title, position: page["time"]?.doubleValue ?? 0)
        new.youtube = true
        new.hasRemote = false
        new.appID = YouTubeCast.app
        new.live = page["live"]?.boolValue ?? false
        if let length = page["duration"]?.doubleValue, length > 0 { new.duration = length }
        session = new
        // The page's own copy stops at once. A TV that has to wake first takes a while, and the video should
        // not run on here in the meantime. It plays on if the TV does not take it.
        let wasPlaying = page["playing"]?.boolValue ?? false
        _ = await tab.webView.run(CastSource.pauseScript)
        do {
            let link = CastLink(to: device.endpoint)
            new.link = link
            link.onMessage = { [weak self, weak new] message, json in
                if let new { self?.heard(message, json, in: new) }
            }
            // The TV plays on by itself: a lost link only takes the remote away.
            link.onClosed = { [weak self, weak new] in
                guard let self, let new, self.session === new else { return }
                // A TV that opened YouTube through its own door is watched through that door: it may drop this
                // line while it wakes. Only the volume goes with the line.
                if new.door != nil {
                    new.link = nil
                    new.volume = nil
                    return
                }
                Task { await self.stop(tellTV: false, keepPlace: false) }
            }
            do { try await link.open() } catch { throw CastProblem.unreachable }
            try alive(new)
            let can = try? await link.ask(CastTalk.receiver, ["type": .string("GET_APP_AVAILABILITY"), "appId": .array([.string(YouTubeCast.app)])], wait: 6)
            try alive(new)
            let from = new.live ? 0 : new.now()
            var screen: String?
            if can?["availability"]?[YouTubeCast.app]?.stringValue == "APP_AVAILABLE" {
                let app = try await launch(on: link, in: new)
                try alive(new)
                new.app = app
                link.send(CastTalk.connect(to: app.transport))
                screen = try await screenID(of: app, on: link, in: new)
            } else {
                // A TV that is no Chromecast opens YouTube through its own door, the way a phone does.
                guard let host = link.remoteHost, let door = await DialDoor.youTube(on: host) else { throw CastProblem.noYouTube }
                try alive(new)
                new.door = door.url
                screen = try await openYouTube(at: door, video: id, from: from, in: new)
                // The TV's volume, for the bar.
                link.tell(CastTalk.receiver, ["type": .string("GET_STATUS")])
            }
            try alive(new)

            // With the screen's name, YouTube lets Kea say what to play, and pause it. A TV whose app never
            // names its screen still plays the video it was opened on; then only Stop is left.
            if let screen {
                guard let pass = YouTubeCast.token(in: try await Self.askYouTube(YouTubeCast.tokenAddress, YouTubeCast.tokenBody(screen: screen))) else {
                    throw CastProblem.youtube
                }
                try alive(new)
                let opened = try await Self.askYouTube(YouTubeCast.bindAddress(nil, request: 0), YouTubeCast.openBody(id: "kea-" + UUID().uuidString.lowercased()), pass: pass)
                let answer = String(decoding: opened, as: UTF8.self)
                guard let talk = YouTubeCast.session(in: answer) else { throw CastProblem.youtube }
                try alive(new)
                var lounge = CastSession.Lounge(pass: pass, talk: talk, request: 1, said: 0)
                // Opened through its door, the app is on the video already.
                if YouTubeCast.nowPlaying(in: answer) != id {
                    _ = try await Self.askYouTube(YouTubeCast.bindAddress(talk, request: lounge.request), YouTubeCast.playBody(video: id, at: from, said: lounge.said), pass: pass)
                    lounge.request += 1
                    lounge.said += 1
                    try alive(new)
                }
                new.lounge = lounge
                new.canPause = true
            }

            new.started = true
            new.state = .playing
            new.place(from)
            _ = await tab.webView.run(CastSource.pauseScript)
            if let door = new.door {
                // The door says when YouTube on the TV was closed, or the TV switched off: then the bar goes too.
                new.poll = Task { [weak self, weak new] in
                    var silent = 0
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(5))
                        guard !Task.isCancelled, let self, let new, self.session === new else { return }
                        let now = await DialDoor.state(of: door)
                        silent = now == nil ? silent + 1 : 0
                        guard !Task.isCancelled, self.session === new else { return }
                        if now?.running == false || silent >= 4 {
                            await self.stop(tellTV: false, keepPlace: false)
                            return
                        }
                    }
                }
            }
            // A Chromecast's YouTube is asked how far it is. When it answers, the bar gets its skip and place.
            if let app = new.app {
                new.poll = Task { [weak self, weak new] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(3))
                        guard !Task.isCancelled, let self, let new, self.session === new else { return }
                        var ask: [String: JSONValue] = ["type": .string("GET_STATUS")]
                        if let id = new.media { ask["mediaSessionId"] = .number(Double(id)) }
                        new.link?.tell(CastTalk.media, to: app.transport, ask)
                    }
                }
            }
            if let index = devices.firstIndex(where: { $0.id == device.id }) {
                devices[index].lastUsed = Date()
                save()
            }
            AppModel.shared.toast("Playing in YouTube on \(device.name)")
        } catch {
            #if DEBUG
            DebugState.castLog.append("youtube failed: \(error) door=\(new.door != nil) opened=\(new.opened)")
            #endif
            guard session === new else { return }
            await stop(saying: Self.text(error as? CastProblem ?? .unreachable, device), tellTV: new.app != nil || new.opened, keepPlace: false)
            if wasPlaying { _ = await tab.webView.run(CastSource.resumeScript) }
        }
    }

    /// Opens YouTube on the TV through the TV's own door, on the video, and waits for the app to name its
    /// screen. A TV that was off takes a while to come up. Nil when the app is up but names no screen.
    private func openYouTube(at door: DialDoor.Door, video id: String, from seconds: Double, in new: CastSession) async throws -> String? {
        let before = await DialDoor.state(of: door.url)
        new.run = before?.run ?? "run"
        // Already up: it is told what to play in the talk that follows.
        if let before, before.running, let screen = before.screen { return screen }
        let body = DialTV.youTubeBody(code: UUID().uuidString.lowercased(), video: id, at: seconds)
        // A TV that sleeps answers questions but opens nothing. It is woken first, and gets the time it asks
        // for and a little more.
        let asked = Date()
        DialDoor.wake(door)
        var took = await DialDoor.start(door.url, body: body)
        if took == nil, let wake = door.wake {
            let until = asked.addingTimeInterval(Double(wake.seconds) + 8)
            while took == nil, Date() < until {
                try? await Task.sleep(for: .seconds(2))
                try alive(new)
                DialDoor.wake(door)
                took = await DialDoor.start(door.url, body: body)
            }
        }
        guard let took else { throw CastProblem.asleep }
        guard took else { throw CastProblem.youtube }
        new.opened = true
        // Up to 40 seconds to come up, and once up a few more to name its screen.
        var up = 0
        for _ in 0..<40 where up < 8 {
            try? await Task.sleep(for: .seconds(1))
            try alive(new)
            guard let now = await DialDoor.state(of: door.url) else { continue }
            new.run = now.run
            if now.running, let screen = now.screen { return screen }
            if now.running { up += 1 }
        }
        guard up > 0 else { throw CastProblem.youtube }
        return nil
    }

    /// Asks the YouTube app on the TV which screen it is. The app answers once it is up, so the question is
    /// put again every two seconds for a while.
    private func screenID(of app: CastReceiverStatus.App, on link: CastLink, in new: CastSession) async throws -> String {
        let asking = Task { [weak new, weak link] in
            for _ in 0..<8 {
                guard !Task.isCancelled, let link else { return }
                link.send(CastMessage(destination: app.transport, namespace: YouTubeCast.namespace, payload: YouTubeCast.askScreen))
                try? await Task.sleep(for: .seconds(2))
            }
            guard !Task.isCancelled, let new, let waiting = new.screen else { return }
            new.screen = nil
            waiting.resume(throwing: CastProblem.youtube)
        }
        defer { asking.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            new.screen = continuation
        }
    }

    private func alive(_ new: CastSession) throws {
        guard session === new else { throw CancellationError() }
    }

    static func text(_ problem: CastProblem, _ device: CastDevice) -> String {
        switch problem {
        case .locked: return "This video is locked by its site, so it can’t be sent to a TV."
        case .hidden: return "This site’s video can’t be sent to a TV."
        case .unreachable: return "Kea could not reach \(device.name). Check that it is on."
        case .refused: return "\(device.name) could not play this video."
        case .noYouTube: return "\(device.name) has no YouTube app that takes a video from a computer. Try File › AirPlay Video."
        case .youtube: return "YouTube on \(device.name) did not take the video. Try again in a moment."
        case .asleep: return "\(device.name) is off and did not wake up. Turn it on and try again."
        }
    }

    /// Opens the TV's plain player, and waits until the TV says it is up.
    private func launch(on link: CastLink, in new: CastSession) async throws -> CastReceiverStatus.App {
        let timeout = Task { [weak new] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let new, let waiting = new.launch else { return }
            new.launch = nil
            waiting.resume(throwing: CastProblem.refused)
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            new.launch = continuation
            link.tell(CastTalk.receiver, ["type": .string("LAUNCH"), "appId": .string(new.appID)])
        }
    }

    private func heard(_ message: CastMessage, _ json: JSONValue, in current: CastSession) {
        let type = json["type"]?.stringValue
        #if DEBUG
        if DebugState.castLog.count < 400, type != "PONG", type != "PING" {
            DebugState.castLog.append("\(message.namespace.split(separator: ".").last ?? "") \(String(message.payload.prefix(420)))")
        }
        #endif
        let name = current.device.name
        if let status = CastReceiverStatus(json) {
            if let level = status.volume { current.volume = level }
            if let waiting = current.launch {
                if let app = status.apps.first(where: { $0.id == current.appID }) {
                    current.launch = nil
                    waiting.resume(returning: app)
                }
            } else if current.started, let mine = current.app, !status.apps.contains(where: { $0.session == mine.session }) {
                // Something else took the TV, or the player was closed with the TV's remote.
                Task { await stop(saying: "Stopped on \(name)", tellTV: false) }
            }
        } else if type == "LAUNCH_ERROR", let waiting = current.launch {
            current.launch = nil
            waiting.resume(throwing: CastProblem.refused)
        } else if let screen = YouTubeCast.screenID(in: json) {
            if let waiting = current.screen {
                current.screen = nil
                waiting.resume(returning: screen)
            }
        } else if let status = CastMediaStatus(json) {
            took(status, in: current)
        } else if type == "MEDIA_STATUS", current.started, !current.youtube, json["status"]?.arrayValue?.isEmpty == true {
            // The player let go of the video.
            Task { await stop(tellTV: true, keepPlace: false) }
        } else if type == "CLOSE", current.started, message.source == current.app?.transport {
            Task { await stop(saying: "Stopped on \(name)", tellTV: false) }
        }
    }

    private func took(_ status: CastMediaStatus, in current: CastSession) {
        if current.youtube {
            // The TV's YouTube app says nothing until it plays, and gives each video a number of its own.
            guard current.started else { return }
            if status.state == .idle {
                // It is idle between videos and while one loads. Only the end of the video ends the cast, and
                // the TV keeps its YouTube open.
                if status.idleReason == "FINISHED", current.media == status.session, session === current {
                    Task { await stop(tellTV: false, keepPlace: false) }
                }
                return
            }
            current.media = status.session
            if !current.hasRemote { current.hasRemote = true }
        }
        guard current.media == nil || current.media == status.session else { return }
        if let length = status.duration, length > 0, !current.live { current.duration = length }
        switch status.state {
        case .playing: current.state = .playing
        case .paused: current.state = .paused
        case .buffering, .loading: current.state = .buffering
        case .idle:
            guard current.started, session === current else { return }
            let name = current.device.name
            switch status.idleReason {
            case "FINISHED": Task { await stop(tellTV: true, keepPlace: false) }
            case "ERROR": Task { await stop(saying: "\(name) could not play this video.", tellTV: true) }
            default: Task { await stop(saying: "Stopped on \(name)", tellTV: true) }
            }
            return
        }
        current.place(status.position)
    }

    /// Ends the cast. The page's own video goes to where the TV got to, and stays paused.
    func stop(saying text: String? = nil, tellTV: Bool = true, keepPlace: Bool = true) async {
        guard let old = session else { return }
        session = nil
        let place = old.now()
        if tellTV, let door = old.door {
            await DialDoor.stop(door, run: old.run)
        } else if tellTV, let link = old.link, link.isOpen, let app = old.app {
            link.tell(CastTalk.receiver, ["type": .string("STOP"), "sessionId": .string(app.session)])
            // A moment for it to go out before the line closes.
            try? await Task.sleep(for: .milliseconds(200))
        }
        old.end()
        // Without word from the TV on how far it got, the page's own copy stays where it was.
        if keepPlace, old.started, old.hasRemote, !old.live, let tab = old.tab {
            _ = await tab.webView.run(CastSource.placeScript, ["t": place])
        }
        if let text { AppModel.shared.toast(text) }
    }

    // MARK: The remote

    func togglePlay() {
        guard let current = session else { return }
        let pause = current.state == .playing || current.state == .buffering
        if let link = current.link, let app = current.app, let id = current.media {
            link.tell(CastTalk.media, to: app.transport, ["type": .string(pause ? "PAUSE" : "PLAY"), "mediaSessionId": .number(Double(id))])
        } else if var lounge = current.lounge {
            // The TV's YouTube app takes the word through YouTube.
            let address = YouTubeCast.bindAddress(lounge.talk, request: lounge.request)
            let body = YouTubeCast.sayBody(pause ? "pause" : "play", said: lounge.said)
            let pass = lounge.pass
            lounge.request += 1
            lounge.said += 1
            current.lounge = lounge
            Task { _ = try? await Self.askYouTube(address, body, pass: pass) }
        } else {
            return
        }
        // The bar answers at once. The TV's own word follows.
        current.place(current.now())
        current.state = pause ? .paused : .playing
    }

    func seek(to seconds: Double) {
        guard let current = session, !current.live, let link = current.link, let app = current.app, let id = current.media else { return }
        let target = max(0, min(seconds, (current.duration ?? seconds) - 1))
        link.tell(CastTalk.media, to: app.transport, ["type": .string("SEEK"), "mediaSessionId": .number(Double(id)), "currentTime": .number((target * 10).rounded() / 10)])
        current.place(target)
    }

    func skip(_ seconds: Double) {
        guard let current = session else { return }
        seek(to: current.now() + seconds)
    }

    func setVolume(_ level: Double) {
        guard let current = session, let link = current.link else { return }
        let level = max(0, min(level, 1))
        link.tell(CastTalk.receiver, ["type": .string("SET_VOLUME"), "volume": .object(["level": .number((level * 100).rounded() / 100)])])
        current.volume = level
    }

    // MARK: What tabs tell

    /// A tab's video started: is it one a TV can take? The answer decides whether the tab offers to cast.
    func noticed(_ tab: WebTab) {
        Task { [weak tab] in
            // A moment for the player to settle on its video.
            try? await Task.sleep(for: .milliseconds(700))
            guard let tab else { return }
            let can = await CastSource.canSend(tab)
            if tab.castable != can { tab.castable = can }
        }
    }

    /// The tab moved to another page, or closed: its cast ends with it.
    func left(_ tab: WebTab) {
        if waitingTab === tab { waitingTab = nil }
        guard let session, session.tab === tab else { return }
        // A video in the TV's own YouTube app plays on without the page.
        Task { await stop(tellTV: !session.youtube, keepPlace: false) }
    }

    /// Kea is quitting. The video came through this Mac, so the TV is told to stop.
    func quit() {
        guard let old = session else { return }
        session = nil
        // A video in the TV's own YouTube app does not need this Mac: it plays on.
        if !old.youtube, let link = old.link, link.isOpen, let app = old.app {
            link.tell(CastTalk.receiver, ["type": .string("STOP"), "sessionId": .string(app.session)])
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        old.end()
    }

    /// Rows for the page's right-click menu.
    func menuRows(for tab: WebTab) -> [NSMenuItem] {
        if let session, session.tab === tab {
            return [PageMenu.row("Stop Casting to \(session.device.name)", "play.tv.fill") { [weak self] in Task { await self?.stop() } }]
        }
        if devices.isEmpty {
            return [PageMenu.row("Cast Video to a TV…", "tv.fill") { [weak self, weak tab] in
                if let tab { self?.cast(tab) }
            }]
        }
        return sorted.prefix(3).map { device in
            PageMenu.row("Cast Video to \(device.name)", "tv.fill") { [weak self, weak tab] in
                if let tab { self?.cast(tab, to: device) }
            }
        }
    }

    #if DEBUG
    /// Test runs add a stand-in TV by its address.
    func addForTest(_ device: CastDevice) {
        devices.removeAll { $0.id == device.id }
        devices.append(device)
        save()
    }
    #endif
}

/// Finds the video a page is playing, and the address a TV can fetch it from.
@MainActor
enum CastSource {
    struct Video {
        var url: URL
        var page: URL?
        var title: String
        var site: String?
        var poster: String?
        var position: Double
        var duration: Double?
        var live = false
        /// Stream lists the page loaded, newest first, when its player hides the address it plays.
        var lists: [URL] = []
    }

    enum Found { case video(Video), none, locked, hidden }

    /// What the TV must be told about a stream.
    struct Stream { var kind: String; var mp4Pieces: Bool }

    /// The video that plays with sound, else one that plays, else the largest. Kea keeps hold of it, to pause
    /// it while the TV plays and to put it where the TV got to.
    private static let pick = """
        const all = [...document.querySelectorAll('video')].filter(v => v.readyState > 0 || v.currentSrc || v.src);
        const area = v => v.offsetWidth * v.offsetHeight;
        const video = all.find(v => !v.paused && !v.muted && v.volume > 0) || all.find(v => !v.paused) || all.sort((a, b) => area(b) - area(a))[0];
        const lists = () => [...new Set(performance.getEntriesByType('resource').map(e => e.name)
          .filter(n => /\\.m3u8(\\?|#|$)/i.test(n) || /[?&](format|type)=m3u8/i.test(n)))].slice(-8);
        """

    private static let findScript = pick + """
        if (!video) return {found: 'none'};
        globalThis.__keaCastVideo = video;
        const image = video.poster || (document.querySelector('meta[property="og:image"]') || {}).content || '';
        return {found: 'video', src: video.currentSrc || video.src || '', lists: lists(), here: location.href,
                time: video.currentTime || 0, duration: isFinite(video.duration) ? video.duration : 0, live: video.duration === Infinity,
                locked: !!video.mediaKeys, title: document.title, site: location.hostname, poster: /^https:/i.test(image) ? image : ''};
        """

    private static let canScript = pick + """
        if (!video || video.mediaKeys) return false;
        const src = video.currentSrc || video.src || '';
        if (/^https?:/i.test(src)) return !/\\.mpd(\\?|#|$)/i.test(src);
        if (/^file:/i.test(src)) return src === location.href;
        return lists().length > 0;
        """

    /// What a YouTube page plays now. While an ad runs the video itself has not begun.
    static let youTubeScript = pick + """
        if (!video) return {found: false};
        globalThis.__keaCastVideo = video;
        const player = document.querySelector('#movie_player');
        const ad = !!(player && player.classList.contains('ad-showing'));
        const title = document.title.replace(/^\\(\\d+\\)\\s*/, '').replace(/ - YouTube( Music)?$/, '');
        return {found: true, time: ad ? 0 : (video.currentTime || 0), duration: ad || !isFinite(video.duration) ? 0 : video.duration,
                live: !ad && video.duration === Infinity, title: title, playing: !video.paused};
        """

    static let pauseScript = "const v = globalThis.__keaCastVideo; if (v && !v.paused) v.pause(); return true;"
    static let resumeScript = "const v = globalThis.__keaCastVideo; if (v && v.paused) { const p = v.play(); if (p) p.catch(() => {}); } return true;"
    static let placeScript = "const v = globalThis.__keaCastVideo; if (v && isFinite(t)) { try { v.currentTime = t; } catch (e) {} } return true;"

    /// A quick answer for the tab's offer to cast. Nothing is fetched.
    static func canSend(_ tab: WebTab) async -> Bool {
        await tab.webView.run(canScript).boolValue ?? false
    }

    static func find(in tab: WebTab) async -> Found {
        let found = await tab.webView.run(findScript)
        guard found["found"]?.stringValue == "video" else { return .none }
        // A video locked with a rights system plays only where its site lets it. Kea does not get round that.
        if found["locked"]?.boolValue == true { return .locked }
        let title = found["title"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? tab.title
        let length = found["duration"]?.doubleValue ?? 0
        var video = Video(url: URL(fileURLWithPath: "/"), page: tab.url, title: title, site: found["site"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
                          poster: found["poster"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }, position: found["time"]?.doubleValue ?? 0,
                          duration: length > 0 ? length : nil, live: found["live"]?.boolValue ?? false)
        let source = found["src"]?.stringValue ?? ""
        if let url = URL(string: source), let scheme = url.scheme?.lowercased() {
            if scheme == "http" || scheme == "https" {
                // DASH lists are not passed on yet.
                guard url.pathExtension.lowercased() != "mpd" else { return .hidden }
                video.url = url
                return .video(video)
            }
            // A file on this Mac goes out only when it is the very file this tab shows.
            if url.isFileURL, let shown = tab.url, shown.isFileURL, shown.standardizedFileURL.path == url.standardizedFileURL.path {
                video.url = shown.standardizedFileURL
                video.page = nil
                video.site = nil
                video.title = shown.deletingPathExtension().lastPathComponent
                return .video(video)
            }
        }
        // The player feeds the video in piece by piece (a "blob:" address). The stream lists it loaded say from where.
        let lists = (found["lists"]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap(URL.init(string:)) }
            .filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
        guard let newest = lists.last else { return .hidden }
        video.url = newest
        video.lists = lists.reversed()
        return .video(video)
    }

    /// Looks at a stream before it goes to a TV: picks the list of qualities when the page loaded several
    /// lists, turns away locked streams, and notes what the TV must be told. Nil for a plain video file.
    static func prepare(_ video: inout Video, in tab: WebTab) async throws -> Stream? {
        let named = CastTalk.kind(of: video.url) == "application/x-mpegURL"
        guard named || !video.lists.isEmpty else { return nil }
        let session = DownloadSession.make(connections: 2)
        defer { session.finishTasksAndInvalidate() }
        let page = tab.url, deskID = tab.desk.id

        func text(_ url: URL) async -> (text: String, from: URL)? {
            let request = DownloadSession.request(url, headers: await Downloads.shared.headers(for: url, page: page, deskID: deskID, topLevel: false))
            guard let (data, response) = try? await session.data(for: request), data.count < 4 << 20, StreamList.isList(data) else { return nil }
            return (String(decoding: data, as: UTF8.self), response.url ?? url)
        }

        var chosen: (url: URL, text: String, from: URL)?
        for url in (video.lists.isEmpty ? [video.url] : Array(video.lists.prefix(6))) {
            guard let got = await text(url) else { continue }
            if HLS.isMaster(got.text) {
                chosen = (url, got.text, got.from)
                break
            }
            if chosen == nil { chosen = (url, got.text, got.from) }
        }
        guard let chosen else {
            // Not a stream list after all: a plain file with a misleading name is sent as it is.
            if named, video.lists.isEmpty { throw CastProblem.refused }
            throw CastProblem.hidden
        }
        video.url = chosen.url
        var pieces = chosen.text
        if HLS.isMaster(chosen.text) {
            guard !StreamList.isProtected(chosen.text) else { throw CastProblem.locked }
            if let first = HLS.variants(chosen.text, base: chosen.from).first, let got = await text(first.url) { pieces = got.text }
        }
        guard !StreamList.isProtected(pieces) else { throw CastProblem.locked }
        if !HLS.isMaster(pieces) { video.live = !pieces.contains("#EXT-X-ENDLIST") }
        if video.live { video.duration = nil }
        return Stream(kind: "application/x-mpegURL", mp4Pieces: StreamList.hasMP4Pieces(pieces))
    }
}
