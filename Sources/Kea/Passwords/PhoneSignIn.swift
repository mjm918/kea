import AppKit
import CoreBluetooth
import CoreImage
import CryptoKit
import KeaCore
import SwiftUI

/// What carries the sealed messages between the Mac and the phone.
@MainActor
protocol PhoneRelay: AnyObject {
    func send(_ data: Data) async throws
    func receive() async throws -> Data
    func close()
}

/// One sign-in (or one new passkey) done with a phone. Kea shows a QR code; the phone scans it, says hello over
/// Bluetooth to prove it is near, and the two finish through the phone maker's relay with their own encryption on
/// top. The passkey never leaves the phone, and nothing is kept on the Mac afterwards: each time starts from a new
/// code. The rules are in `PhoneLink`.
@MainActor
final class PhoneSignIn {
    struct Ask {
        enum What {
            case signIn(allowed: [Data])
            case create(siteName: String, account: PhoneRequest.Account, algorithms: [Int], exclude: [Data],
                        keepOnPhone: Bool, keepProof: Bool)
        }

        var what: What
        var rpID: String
        var clientDataHash: Data
        /// The site wants the phone to check its owner (face, finger or code). Phones do anyway.
        var wantsOwnerCheck: Bool
        /// A new passkey could be kept in Kea instead.
        var offerKea = false
    }

    enum Outcome {
        case signedIn(PhoneRequest.SignedIn)
        case created(PhoneRequest.Created)
        case cancelled
        case keepInKea
        case failed(text: String, pageError: String)
    }

    private enum Problem: Error { case notThePhone, unreadable, phoneLeft }

    /// The page's number for the request this answers.
    let requestID: Int
    private let ask: Ask
    private let model = PhoneSheetModel()
    private var radio: PhoneRadio?
    private var relay: PhoneRelay?
    private var work: Task<Outcome, Never>?
    private var watchdog: Task<Void, Never>?
    private var sheet: NSWindow?
    private weak var parent: NSWindow?
    private var hearing: CheckedContinuation<PhoneLink.Hello?, Never>?
    private var ended: Outcome?
    private var slow = false
    /// Hello notes heard over Bluetooth that were not for this code (other phones, or noise). For the fault trail.
    private var strangers = 0

    /// The phone sign-in on screen, for test runs.
    private(set) static weak var open: PhoneSignIn?

    #if DEBUG
    /// Test runs: a stand-in takes the place of Bluetooth. Given the QR code's text, it gives the hello a phone would
    /// send, and its end of a relay in memory; with no relay of its own, Kea goes through the real one.
    static var standIn: ((String) async -> (advert: Data, relay: PhoneRelay?)?)?
    /// How long the stand-in takes to "scan" the code.
    static var standInDelay: Duration = .milliseconds(300)
    #endif

    init(_ ask: Ask, requestID: Int) {
        self.ask = ask
        self.requestID = requestID
    }

    private var making: Bool { if case .create = ask.what { return true }; return false }

    /// Shows the code and waits for the phone's answer, or for the user to stop.
    func run(in window: NSWindow) async -> Outcome {
        let identity = P256.KeyAgreement.PrivateKey()
        let secret = VaultCrypto.randomBytes(PhoneLink.secretSize)
        let text = PhoneLink.qrText(identity: identity.publicKey, secret: secret, kind: making ? .create : .signIn)
        model.code = Self.qrImage(text)
        model.title = making ? "Save a passkey on your phone" : "Sign in with your phone"
        model.detail = making
            ? "Scan this code with the camera of the phone that should keep the passkey for \(ask.rpID)."
            : "Scan this code with the camera of the phone that has your passkey for \(ask.rpID)."
        model.offerKea = ask.offerKea
        model.onCancel = { [weak self] in self?.cancel() }
        model.onKea = { [weak self] in self?.cancel(.keepInKea) }
        present(in: window)
        Self.open = self

        let task = Task { await self.talk(identity: identity, secret: secret, text: text) }
        work = task
        let outcome = await task.value
        watchdog?.cancel()
        radio?.stop()
        relay?.close()
        dismiss()
        return ended ?? outcome
    }

    /// Stops: the user pressed Cancel, or the page moved on.
    func cancel(_ outcome: Outcome = .cancelled) {
        guard ended == nil else { return }
        ended = outcome
        work?.cancel()
        radio?.stop()
        relay?.close()
        hearing?.resume(returning: nil)
        hearing = nil
    }

    /// What is on screen, for test runs.
    var summary: String {
        let stage: String
        switch model.stage {
        case .waiting: stage = "waiting"
        case .connecting: stage = "connecting"
        case .onPhone: stage = "onPhone"
        }
        return "stage=\(stage) title=\(model.title) kea=\(model.offerKea) code=\(model.code != nil)"
    }

    #if DEBUG
    /// Draws the sheet into a picture file, for looking at it in test runs.
    func snapshot(to path: String) -> Bool {
        guard let view = sheet?.contentView, let layer = view.layer else { return false }
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return false }
        context.scaleBy(x: 2, y: 2)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            context.setFillColor(NSColor.windowBackgroundColor.cgColor)
        }
        context.fill(CGRect(origin: .zero, size: size))
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        layer.render(in: context)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// Puts the sheet in a state by hand, for looking at each one in test runs.
    func show(stage: PhoneSheetModel.Stage, radio: CBManagerState) {
        model.stage = stage
        model.radio = radio
    }
    #endif

    // MARK: Talking to the phone

    private func talk(identity: P256.KeyAgreement.PrivateKey, secret: Data, text: String) async -> Outcome {
        guard let hello = await firstHello(secret: secret, text: text) else {
            Passkeys.shared.note("phone: stopped while waiting for the phone (Bluetooth \(PhoneRadio.name(model.radio)), \(strangers) notes heard that were not for this code)")
            return .cancelled
        }
        // Stopped in the moment between the phone's hello and here.
        guard ended == nil else { return .cancelled }
        let host = PhoneLink.relayHost(hello.relay) ?? "?"
        Passkeys.shared.note("phone: heard it nearby, meeting at \(host)")
        model.stage = .connecting
        // The phone is already waiting at the relay, so this part is quick or it is broken.
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, self.model.stage == .connecting else { return }
            self.slow = true
            self.relay?.close()
        }
        do {
            let relay = try connect(hello: hello, secret: secret)
            self.relay = relay
            var handshake = PhoneLink.Handshake(handshakeKey: PhoneLink.handshakeKey(secret: secret, hello: hello), identity: identity)
            guard let opening = handshake.opening() else { throw Problem.unreadable }
            try await relay.send(opening)
            guard var channel = handshake.finish(try await relay.receive()) else { throw Problem.notThePhone }
            guard let first = channel.open(try await relay.receive()), let welcome = PhoneLink.welcome(first) else { throw Problem.unreadable }
            watchdog?.cancel()
            Passkeys.shared.note("phone: connected and checked; the request is on the phone")
            model.stage = .onPhone

            guard let sealed = channel.seal(PhoneLink.frame(.request, request(for: welcome), typed: welcome.typed)) else { throw Problem.unreadable }
            try await relay.send(sealed)
            while true {
                guard let plain = channel.open(try await relay.receive()), let message = PhoneLink.unframe(plain, typed: welcome.typed) else {
                    throw Problem.unreadable
                }
                switch message.kind {
                case .update:
                    // The phone offering to be remembered by this Mac. Kea keeps nothing; go on waiting.
                    continue
                case .request:
                    // Say goodbye, so the phone closes its side at once.
                    if welcome.typed, let bye = channel.seal(PhoneLink.frame(.shutdown, Data(), typed: true)) { try? await relay.send(bye) }
                    return try read(message.body)
                case .shutdown:
                    throw Problem.phoneLeft
                case .json:
                    throw Problem.unreadable
                }
            }
        } catch let failure as PhoneRequest.Failure {
            if case .refused(let code) = failure { Passkeys.shared.note("phone: said no (code \(code))") }
            return .failed(text: failure.text, pageError: failure.pageError)
        } catch {
            if ended != nil || (Task.isCancelled && !slow) { return .cancelled }
            let text: String
            switch error {
            case Problem.notThePhone: text = "That was not the phone that scanned the code. Try again."
            case Problem.unreadable: text = "Kea could not read what the phone sent. Try again."
            // The line dropped after the request reached the phone: stopped there, or the phone went offline.
            case _ where model.stage == .onPhone: text = "The phone ended the sign-in before answering."
            default: text = "Kea could not reach your phone. Check that the Mac and the phone are online, then try again."
            }
            Passkeys.shared.note("phone: failed while \(model.stage == .onPhone ? "waiting for the answer" : "connecting") (\(slow ? "too slow" : String(describing: type(of: error))))")
            return .failed(text: text, pageError: "NotAllowedError: The request was not allowed.")
        }
    }

    private func request(for welcome: PhoneLink.Welcome) -> Data {
        let verify = ask.wantsOwnerCheck && welcome.verifiesOwner
        switch ask.what {
        case .signIn(let allowed):
            return PhoneRequest.signIn(rpID: ask.rpID, clientDataHash: ask.clientDataHash, allowed: allowed, verifyOwner: verify)
        case .create(let siteName, let account, let algorithms, let exclude, let keepOnPhone, _):
            return PhoneRequest.create(rpID: ask.rpID, rpName: siteName, account: account, clientDataHash: ask.clientDataHash,
                                       algorithms: algorithms, exclude: exclude, keepOnPhone: keepOnPhone && welcome.keepsPasskeys,
                                       verifyOwner: verify)
        }
    }

    private func read(_ answer: Data) throws -> Outcome {
        switch ask.what {
        case .signIn: return .signedIn(try PhoneRequest.signedIn(answer))
        case .create(_, _, _, _, _, let keepProof): return .created(try PhoneRequest.created(answer, keepProof: keepProof))
        }
    }

    /// Waits for the phone that scanned this code to say hello over Bluetooth.
    private func firstHello(secret: Data, text: String) async -> PhoneLink.Hello? {
        guard ended == nil else { return nil }
        #if DEBUG
        if let standIn = Self.standIn {
            model.radio = .poweredOn
            try? await Task.sleep(for: Self.standInDelay)
            guard let phone = await standIn(text), ended == nil else { return nil }
            relay = phone.relay
            return PhoneLink.hello(advert: phone.advert, secret: secret)
        }
        #endif
        return await withCheckedContinuation { continuation in
            hearing = continuation
            let radio = PhoneRadio()
            self.radio = radio
            radio.onState = { [weak self] state in
                guard let self, self.model.radio != state else { return }
                self.model.radio = state
                Passkeys.shared.note("phone: Bluetooth is \(PhoneRadio.name(state))")
            }
            radio.onAdvert = { [weak self] advert in
                // Every phone signing in nearby sends these; only the one that scanned this code can be read.
                guard let self, let waiting = self.hearing else { return }
                guard let hello = PhoneLink.hello(advert: advert, secret: secret) else { self.strangers += 1; return }
                self.hearing = nil
                self.radio?.stop()
                self.radio = nil
                waiting.resume(returning: hello)
            }
            radio.start()
        }
    }

    private func connect(hello: PhoneLink.Hello, secret: Data) throws -> PhoneRelay {
        if let relay { return relay }
        guard let url = PhoneLink.meetingURL(hello: hello, secret: secret) else { throw Problem.unreadable }
        return WebSocketRelay(url: url)
    }

    // MARK: The sheet

    private func present(in window: NSWindow) {
        let host = NSHostingController(rootView: PhoneSheet(model: model))
        let panel = NSWindow(contentViewController: host)
        panel.styleMask = [.titled, .fullSizeContentView]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        sheet = panel
        parent = window
        window.beginSheet(panel)
    }

    private func dismiss() {
        if let sheet { parent?.endSheet(sheet) }
        sheet = nil
        if Self.open === self { Self.open = nil }
    }

    /// The code as a picture with hard edges, big enough to stay sharp.
    static func qrImage(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let small = filter.outputImage else { return nil }
        let big = small.samplingNearest().transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let image = CIContext().createCGImage(big, from: big.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

/// The relay as it really is: a web socket to the phone maker's server. It sees who connects and how much is said,
/// never what: that is sealed between the Mac and the phone.
@MainActor
final class WebSocketRelay: PhoneRelay {
    private let session = URLSession(configuration: .ephemeral)
    private let task: URLSessionWebSocketTask

    init(url: URL) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("fido.cable", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        request.setValue("wss://\(url.host ?? "")", forHTTPHeaderField: "Origin")
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = 1 << 20
        task.resume()
    }

    func send(_ data: Data) async throws {
        try await task.send(.data(data))
    }

    func receive() async throws -> Data {
        switch try await task.receive() {
        case .data(let data): return data
        default: throw URLError(.cannotParseResponse)
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}

/// Listens for phones saying hello over Bluetooth. Kea connects to nothing: it only hears the short notes phones
/// send out, and can read the one meant for the code on screen.
@MainActor
final class PhoneRadio: NSObject, CBCentralManagerDelegate {
    var onState: ((CBManagerState) -> Void)?
    var onAdvert: ((Data) -> Void)?
    private var central: CBCentralManager?

    /// The two labels phones put the note under: the standard's, and the older one from Google.
    nonisolated(unsafe) private static let labels = [CBUUID(string: "FFF9"), CBUUID(string: "FDE2")]

    func start() {
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func stop() {
        guard let central else { return }
        if central.state == .poweredOn { central.stopScan() }
        central.delegate = nil
        self.central = nil
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            onState?(state)
            // A phone repeats its note for a few seconds; hear every one, not just the first from each device.
            if state == .poweredOn { self.central?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]) }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard let all = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] else { return }
        let notes = Self.labels.compactMap { all[$0] }.filter { $0.count == PhoneLink.advertSize }
        guard !notes.isEmpty else { return }
        MainActor.assumeIsolated {
            for note in notes { onAdvert?(note) }
        }
    }

    nonisolated static func name(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "on"
        case .poweredOff: return "off"
        case .unauthorized: return "not allowed for Kea"
        case .unsupported: return "missing on this Mac"
        case .resetting: return "restarting"
        default: return "starting"
        }
    }
}

// MARK: - The sheet

@MainActor @Observable
final class PhoneSheetModel {
    enum Stage { case waiting, connecting, onPhone }

    var stage = Stage.waiting
    var radio = CBManagerState.unknown
    var code: NSImage?
    var title = ""
    var detail = ""
    var offerKea = false
    @ObservationIgnored var onCancel: () -> Void = {}
    @ObservationIgnored var onKea: () -> Void = {}
}

struct PhoneSheet: View {
    let model: PhoneSheetModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var change: Animation { reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.35) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 18) {
                code
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.title)
                        .font(.system(size: 14, weight: .semibold))
                    Text(model.stage == .waiting ? model.detail : "Your phone found this Mac. Follow the steps on the phone to finish.")
                        .font(.system(size: 13))
                        .contentTransition(.opacity)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    status
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(height: 176)
            HStack {
                if model.offerKea {
                    Button("Save in Kea Instead") { model.onKea() }
                }
                Spacer()
                Button("Cancel") { model.onCancel() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 500)
        .animation(change, value: model.stage)
        .animation(change, value: model.radio)
    }

    /// The code, on white so a camera reads it in dark mode too. Once the phone has it, it steps back.
    private var code: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white)
            if let image = model.code {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .padding(12)
                    .opacity(model.stage == .waiting ? 1 : 0.08)
                    .accessibilityLabel("QR code to scan with your phone")
            }
            if model.stage != .waiting {
                Image(systemName: model.stage == .onPhone ? "iphone.gen3.radiowaves.left.and.right" : "iphone.gen3")
                    .font(.system(size: 50, weight: .regular))
                    .foregroundStyle(.black.opacity(0.8))
                    .contentTransition(.symbolEffect(.replace))
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .frame(width: 176, height: 176)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.black.opacity(0.08)))
    }

    private enum Trouble { case off, denied, missing }

    private var trouble: Trouble? {
        guard model.stage == .waiting else { return nil }
        switch model.radio {
        case .poweredOff: return .off
        case .unauthorized: return .denied
        case .unsupported: return .missing
        default: return nil
        }
    }

    @ViewBuilder private var status: some View {
        if let trouble {
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    Text(trouble == .off ? "Bluetooth is off. Kea needs it to tell that your phone is near."
                         : trouble == .denied ? "Kea is not allowed to use Bluetooth. It needs it to tell that your phone is near."
                         : "This Mac has no Bluetooth, so Kea can't tell that your phone is near.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.system(size: 12))
                if trouble != .missing {
                    Button(trouble == .off ? "Open Bluetooth Settings" : "Open Privacy Settings") {
                        let link = trouble == .off ? "x-apple.systempreferences:com.apple.BluetoothSettings"
                            : "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"
                        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
                    }
                    .buttonStyle(.link)
                    .underline()
                    .font(.system(size: 12))
                    .padding(.leading, 22)
                }
            }
            .transition(.opacity)
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(words)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
            .transition(.opacity)
        }
    }

    private var words: String {
        switch model.stage {
        case .waiting: return model.radio == .poweredOn ? "Waiting for your phone…" : "Getting Bluetooth ready…"
        case .connecting: return "Connecting to your phone…"
        case .onPhone: return "Finish on your phone."
        }
    }
}
