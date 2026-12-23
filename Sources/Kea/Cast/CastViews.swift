import AppKit
import KeaCore
import SwiftUI

/// A tab's TV button. It shows while the tab plays a video, beside the speaker, and for as long as the tab's
/// video is on a TV. Click it to send the video to the TV you used last, or to stop. A video Kea cannot send
/// itself goes the best way there is: YouTube to the TV's own YouTube app, anything else to the AirPlay picker.
struct TabCast: View {
    let tab: WebTab
    /// The ink to draw with, when it is not the sidebar's.
    var tint: Color?
    var size: CGFloat = 11

    static func shows(for tab: WebTab) -> Bool {
        let casting = Casting.shared
        if casting.session?.tab === tab { return true }
        guard AppModel.shared.settings.castSuggest, !casting.devices.isEmpty, tab.playingSound else { return false }
        return tab.castable || tab.hasVideo || YouTubeCast.videoID(of: tab.url) != nil
    }

    var body: some View {
        let casting = Casting.shared
        if TabCast.shows(for: tab) {
            let session = casting.session?.tab === tab ? casting.session : nil
            let name = session?.device.name ?? casting.preferred?.name ?? "TV"
            Button { casting.toggle(tab) } label: {
                Image(systemName: session == nil ? "tv.fill" : "play.tv.fill")
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.pulse, isActive: session?.state == .starting)
            }
            .buttonStyle(CloseButtonStyle(tint: tint, iconSize: size, weight: .regular))
            .help(session == nil ? "Cast to \(name) (⌃⌘T)" : "Stop Casting to \(name) (⌃⌘T)")
            .accessibilityLabel(session == nil ? "Cast to \(name)" : "Stop Casting to \(name)")
            .contextMenu {
                ForEach(casting.sorted) { device in
                    Button("Cast to \(device.name)") { casting.cast(tab, to: device) }
                }
                Divider()
                Button("TVs…") { (NSApp.delegate as? AppDelegate)?.showSettings(pane: "casting") }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.6)))
        }
    }
}

/// Over the page while its video is on a TV: what plays where, and a small remote.
struct CastBar: View {
    let session: CastSession
    @Environment(\.theme) private var theme
    /// While the knob is dragged the bar shows where it is. The TV jumps when it is let go.
    @State private var dragged: Double?

    var body: some View {
        let casting = Casting.shared
        let starting = session.state == .starting
        HStack(spacing: 12) {
            ZStack {
                if starting || session.state == .buffering {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "play.tv.fill").foregroundStyle(theme.ink.opacity(0.8))
                }
            }
            .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(starting ? "Sending to \(session.device.name)…" : "Playing on \(session.device.name)")
                    .font(theme.font(weight: .medium)).foregroundStyle(theme.ink).lineLimit(1)
                Text(session.title).font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(1)
            }
            .frame(minWidth: 120, maxWidth: 220, alignment: .leading)
            .layoutPriority(1)
            if !starting {
                if !session.hasRemote {
                    // The TV's own app plays it and does not say how far it is: pause when it takes that, the
                    // volume when the TV gives it, and Stop.
                    if session.canPause {
                        remote(session.state == .paused ? "play.fill" : "pause.fill", session.state == .paused ? "Play" : "Pause") { casting.togglePlay() }
                    }
                    Spacer(minLength: 0)
                } else {
                HStack(spacing: 2) {
                    if !session.live {
                        remote("gobackward.10", "Back 10 Seconds") { casting.skip(-10) }
                    }
                    remote(session.state == .paused ? "play.fill" : "pause.fill", session.state == .paused ? "Play" : "Pause") { casting.togglePlay() }
                    if !session.live {
                        remote("goforward.10", "Forward 10 Seconds") { casting.skip(10) }
                    }
                }
                if session.live {
                    Text("Live").font(theme.font(-1, weight: .medium)).foregroundStyle(theme.ink2)
                    Spacer(minLength: 0)
                } else {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let length = session.duration ?? 0
                        let at = dragged ?? session.now(context.date)
                        HStack(spacing: 8) {
                            Text(VideoFinder.clock(at)).frame(minWidth: 34, alignment: .trailing)
                            Slider(value: Binding(get: { min(at, max(length, 1)) }, set: { dragged = $0 }), in: 0...max(length, 1)) { editing in
                                if !editing, let to = dragged {
                                    casting.seek(to: to)
                                    dragged = nil
                                }
                            }
                            .controlSize(.small)
                            .disabled(length <= 0)
                            .frame(minWidth: 90)
                            .accessibilityLabel("Position")
                            Text(length > 0 ? VideoFinder.clock(length) : "--:--").frame(minWidth: 34, alignment: .leading)
                        }
                        .font(theme.font(-2)).monospacedDigit().foregroundStyle(theme.ink2)
                    }
                }
                }
                if let volume = session.volume {
                    HStack(spacing: 5) {
                        Image(systemName: volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 11)).foregroundStyle(theme.ink2).frame(width: 16)
                        Slider(value: Binding(get: { volume }, set: { casting.setVolume($0) }), in: 0...1)
                            .controlSize(.small).frame(width: 72)
                            .accessibilityLabel("TV Volume")
                    }
                    .foregroundStyle(theme.ink2)
                    .help("TV Volume")
                }
            } else {
                Spacer(minLength: 0)
            }
            Button("Stop") { Task { await casting.stop() } }
                .buttonStyle(BarButtonStyle())
                .help("Stop Casting (⌃⌘T)")
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 9)
        .frame(maxWidth: 720)
        .panelSurface(radius: 14)
    }

    private func remote(_ symbol: String, _ name: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(CloseButtonStyle(tint: theme.ink, iconSize: 13, weight: .regular))
        .help(name)
        .accessibilityLabel(name)
    }
}

/// Settings › TVs: the TVs Kea sends video to, and the ones on the network that can be added.
struct CastPane: View {
    @Bindable private var app = AppModel.shared
    private let casting = Casting.shared
    private let finder = CastFinder.shared

    var body: some View {
        let saved = casting.sorted
        let ids = Set(saved.map(\.id))
        let near = finder.found.filter { !ids.contains($0.id) }
        let seen = Set(finder.found.map(\.id))
        Form {
            Section {
                if saved.isEmpty {
                    Text("None yet. Turn your TV on, then add it below.").foregroundStyle(.secondary)
                }
                ForEach(saved) { device in
                    HStack(spacing: 10) {
                        Image(systemName: "tv.fill").frame(width: 20).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.name)
                            Text(note(device, seen: seen.contains(device.id), first: saved.count > 1 && device.id == saved.first?.id))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove") { casting.remove(device) }.controlSize(.small)
                    }
                }
            } header: {
                Text("Your TVs")
            } footer: {
                Text("While a tab plays a video, a TV icon shows on the tab. Click it and the video plays on the TV. Right-click a page for the same.")
            }

            Section {
                switch finder.state {
                case .denied:
                    HStack {
                        Text("Kea is not allowed to look for devices on your network.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Open System Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") { NSWorkspace.shared.open(url) }
                        }
                        .controlSize(.small)
                    }
                case .failed:
                    Text("Kea could not look for TVs. Check that this Mac is on Wi-Fi or a cable.").foregroundStyle(.secondary)
                default:
                    if near.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(saved.isEmpty ? "Looking for TVs…" : "Looking for more TVs…").foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach(near) { device in
                    HStack(spacing: 10) {
                        Image(systemName: "tv.fill").frame(width: 20).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.name)
                            let problem = casting.addProblem.flatMap { $0.id == device.id ? $0.text : nil }
                            Text(problem ?? (device.model.isEmpty ? "Google Cast" : device.model)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if casting.adding == device.id {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Add") { Task { await casting.add(device) } }
                                .controlSize(.small)
                                .disabled(casting.adding != nil)
                        }
                    }
                }
            } header: {
                Text("On Your Network")
            } footer: {
                Text("Kea finds Chromecasts and TVs with Google Cast built in. The TV must be on, and on the same network as this Mac. For an Apple TV, use File › AirPlay Video.")
            }

            Section {
                Toggle("Offer to cast on tabs that play a video", isOn: $app.settings.castSuggest)
            } footer: {
                Text("The video goes from the site to the TV through this Mac, so Kea stays open while it plays. Videos locked by their site (most paid films and shows) stay on the Mac.")
            }
        }
        .formStyle(.grouped)
        .onChange(of: app.settings.castSuggest) { _, _ in app.save() }
        .onAppear { finder.start() }
        .onDisappear { finder.stop() }
    }

    private func note(_ device: CastDevice, seen: Bool, first: Bool) -> String {
        var parts: [String] = []
        if !device.model.isEmpty { parts.append(device.model) }
        if casting.session?.device.id == device.id { parts.append("Playing now") } else if seen { parts.append("On") }
        if first { parts.append("The tab button sends here") }
        return parts.isEmpty ? "Google Cast" : parts.joined(separator: " · ")
    }
}
