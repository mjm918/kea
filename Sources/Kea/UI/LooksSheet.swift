import AppKit
import KeaCore
import SwiftUI

/// Looks: change how all of Kea looks. A glass sheet over the window. Settings › Looks shows the same content.
struct LooksSheet: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared
    @Environment(\.chrome) private var chrome
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Looks").font(.system(size: 20, weight: .semibold))
                    Text(browser.desk.lookID != nil
                         ? "The \(browser.desk.name) desk has a look of its own: what you pick here is for this desk."
                         : "Change how all of Kea looks. Every change can be undone.").foregroundStyle(.secondary)
                }
                Spacer()
                Button { browser.looksOpen = false } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close Looks (Esc)")
            }
            LooksContent()
        }
        .padding(24)
        .frame(width: 920)
        .glassBehind(.regular.tint((scheme == .dark ? Color.black : Color.white).opacity(0.35)), in: shape)
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 40, y: 20)
    }
}

/// The gallery, the describe field, accent colours, the glass amount and the history.
/// Compact stacks it all for the narrower Settings pane.
struct LooksContent: View {
    @Environment(\.browser) private var browser
    var compact = false
    private let app = AppModel.shared
    @Environment(\.chrome) private var chrome
    @State private var describe = ""
    @State private var confirmBack: PluginStore.Change?

    /// Apple's own colours. The switch draws each as the same gradient the window will use.
    static let accents: [(name: String, hex: String)] = [
        ("Ocean", "#0A84FF"), ("Grape", "#BF5AF2"), ("Sunset", "#FF9F0A"),
        ("Lagoon", "#64D2FF"), ("Forest", "#32D74B"), ("Graphite", "#8E8E93"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            gallery
            if compact {
                VStack(alignment: .leading, spacing: 22) {
                    describeField
                    accentPicker
                    glassSlider
                    history
                }
            } else {
                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 20) {
                        describeField
                        HStack(alignment: .top, spacing: 28) {
                            accentPicker
                            glassSlider.frame(maxWidth: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    history.frame(width: 340)
                }
            }
        }
        .confirmationDialog("Go back to “\(confirmBack?.title ?? "")”?", isPresented: Binding(get: { confirmBack != nil }, set: { if !$0 { confirmBack = nil } })) {
            Button("Go Back") { if let change = confirmBack { app.store.goBack(to: change.id) }; confirmBack = nil }
            Button("Cancel", role: .cancel) { confirmBack = nil }
        } message: {
            Text("Plugins, switches and the look return to how they were then. This is added to the history, so you can undo it.")
        }
    }

    // MARK: Gallery

    private var gallery: some View {
        let current = app.trialLookID ?? browser.desk.lookID ?? app.settings.lookID
        let items: [(look: Look, record: PluginRecord?)] = [(Look.glass, nil)] + app.host.registry.looks()
            .filter { $0.1.id != Look.glass.id }
            .map { ($0.1, app.host.record($0.0.pluginID)) }
        let cards = ForEach(items, id: \.look.id) { item in
            LookCard(look: item.look, subtitle: subtitle(item.look, item.record), selected: item.look.id == current, ring: ringStops) {
                app.useLook(item.look.id)
            }
        }
        return Group {
            if compact {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 196), spacing: 16, alignment: .top)], alignment: .leading, spacing: 18) { cards }
            } else {
                ScrollView(.horizontal) { HStack(alignment: .top, spacing: 18) { cards }.padding(6) }
                    .scrollIndicators(.never)
                    .padding(-6)
            }
        }
    }

    private func subtitle(_ look: Look, _ record: PluginRecord?) -> String {
        if look.id == Look.glass.id { return "Clear glass in each site’s colours" }
        guard let record else { return "" }
        var text = record.manifest.summary.isEmpty ? record.origin.plainWords : record.manifest.summary
        if app.store.trials.contains(record.id) { text += " · on trial" }
        return text
    }

    private var ringStops: [Color] {
        if let chosen = RGB(css: app.settings.accentColor) { return chosen.gradientStops.map(\.color) }
        return chrome.accentStops.count > 1 && chrome.accentStops != [.accentColor, .accentColor]
            ? chrome.accentStops
            : (RGB(NSColor.controlAccentColor) ?? RGB(r: 0, g: 0.48, b: 1)).gradientStops.map(\.color)
    }

    // MARK: Describe

    private var describeField: some View {
        VStack(alignment: .leading, spacing: 8) {
            label("Describe a look")
            HStack(spacing: 10) {
                Image(systemName: "sparkle").foregroundStyle(.primary.opacity(0.8))
                TextField("Like an old terminal: green text on black, square corners", text: $describe)
                    .textFieldStyle(.plain)
                    .onSubmit(make)
                Button("Make It", action: make)
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .disabled(describe.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.leading, 12).padding(.trailing, 6)
            .frame(height: 44)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        }
    }

    /// The Assistant makes the look as a plugin. It shows at once, on trial, with Keep and Undo.
    private func make() {
        let text = describe.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        guard app.assistantReady, browser.panel(Builtins.assistantPanel) != nil else {
            app.toast("Set up a model for the Assistant in Settings › AI to make looks.")
            return
        }
        browser.looksOpen = false
        browser.showPanel(Builtins.assistantPanel)
        app.assistant.send("Make a new look for Kea: \(text). Let me try it.")
        describe = ""
    }

    // MARK: Accent

    private var accentPicker: some View {
        @Bindable var settings = app
        let chosen = app.settings.accentColor
        return VStack(alignment: .leading, spacing: 8) {
            label("Accent colour")
            HStack(spacing: 8) {
                swatch(name: "From the site", hex: "", fill: AnyShapeStyle(AngularGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink, .red], center: .center)), selected: chosen.isEmpty)
                ForEach(Self.accents, id: \.hex) { accent in
                    let stops = (RGB(css: accent.hex) ?? RGB(r: 0, g: 0.5, b: 1)).gradientStops.map(\.color)
                    swatch(name: accent.name, hex: accent.hex, fill: AnyShapeStyle(LinearGradient(colors: stops, startPoint: .topLeading, endPoint: .bottomTrailing)), selected: chosen == accent.hex)
                }
            }
            Text(chosen.isEmpty ? "From the site" : Self.accents.first { $0.hex == chosen }?.name ?? chosen)
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private func swatch(name: String, hex: String, fill: AnyShapeStyle, selected: Bool) -> some View {
        Button {
            app.settings.accentColor = hex
            app.save()
        } label: {
            Circle().fill(fill)
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                .padding(3)
                .overlay { if selected { Circle().strokeBorder(Color.primary.opacity(0.85), lineWidth: 1.5) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Glass

    private var glassSlider: some View {
        VStack(alignment: .leading, spacing: 8) {
            label("Glass")
            HStack(spacing: 10) {
                Text("Clear").font(.system(size: 12)).foregroundStyle(.secondary)
                Slider(value: Binding(get: { app.settings.glassAmount }, set: { app.settings.glassAmount = $0 }), in: 0...1) { editing in
                    if !editing { app.save() }
                }
                .controlSize(.small)
                Text("Frosted").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .disabled(!app.theme.usesGlass)
            if !app.theme.usesGlass {
                Text("This look has no glass.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: History

    private var history: some View {
        let changes = Array(app.store.history.reversed().prefix(compact ? 6 : 4))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "clock.fill").font(.system(size: 11))
                label("History")
            }
            .foregroundStyle(.secondary)
            if changes.isEmpty {
                Text("Changes to looks and plugins show here. You can go back to any of them.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(changes.enumerated()), id: \.element.id) { index, change in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(change.title).lineLimit(1)
                            Text("\(change.date.formatted(.relative(presentation: .named))) · \(change.by.prefix(1).lowercased() + change.by.dropFirst())")
                                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if index > 0 {
                            Button { confirmBack = change } label: {
                                Label("Go Back", systemImage: "arrow.uturn.backward").font(.system(size: 12, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 9).frame(height: 26)
                            .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(index == 0 ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
    }
}

/// One look in the gallery: a small window drawn in the look's own colours.
private struct LookCard: View {
    let look: Look
    let subtitle: String
    let selected: Bool
    let ring: [Color]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                LookPreview(look: look)
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(LinearGradient(colors: ring, startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2)
                                .padding(-4)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(look.name).font(.system(size: 13, weight: selected ? .semibold : .medium))
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: 196, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(look.name). \(subtitle)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct LookPreview: View {
    let look: Look

    var body: some View {
        let c = look.colors
        let glass = look.id == Look.glass.id
        let ground = RGB(css: c.ground)
        let sideInk = (RGB(css: c.ink) ?? (glass || (ground.map { $0.prefersLightText } ?? false) ? RGB(r: 1, g: 1, b: 1) : RGB(r: 0, g: 0, b: 0))).color
        let page = RGB(css: c.raised) ?? RGB(css: c.panel) ?? (glass ? RGB(r: 16 / 255, g: 20 / 255, b: 24 / 255) : RGB(r: 1, g: 1, b: 1))
        let pageInk: Color = page.prefersLightText ? Color(white: 0.95) : Color(white: 0.15)
        let accent = RGB(css: c.accent)?.color ?? (glass ? Color(.sRGB, red: 1, green: 0.42, blue: 0.17) : .accentColor)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack(alignment: .topLeading) {
            if glass {
                LinearGradient(colors: [Color(.sRGB, red: 0.157, green: 0.196, blue: 0.278), Color(.sRGB, red: 0.082, green: 0.106, blue: 0.149)], startPoint: .top, endPoint: .bottom)
            } else {
                (ground?.color ?? Color(nsColor: .windowBackgroundColor))
            }
            HStack(spacing: 3) {
                Circle().fill(Color(.sRGB, red: 1, green: 0.37, blue: 0.34))
                Circle().fill(Color(.sRGB, red: 1, green: 0.74, blue: 0.18))
                Circle().fill(Color(.sRGB, red: 0.16, green: 0.78, blue: 0.25))
            }
            .frame(width: 21, height: 5)
            .offset(x: 7, y: 7)
            VStack(alignment: .leading, spacing: 5) {
                bar(40, 4, sideInk.opacity(0.4))
                bar(44, 7, sideInk.opacity(0.14))
                bar(36, 4, sideInk.opacity(0.28))
                bar(40, 4, sideInk.opacity(0.28))
            }
            .offset(x: 8, y: 24)
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(page.color)
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                .padding(EdgeInsets(top: 18, leading: 60, bottom: 4, trailing: 4))
            VStack(alignment: .leading, spacing: 5) {
                bar(70, 7, pageInk)
                bar(110, 3, pageInk.opacity(0.45))
                bar(100, 3, pageInk.opacity(0.45))
                bar(92, 3, pageInk.opacity(0.45))
                bar(30, 8, accent).padding(.top, 9)
            }
            .offset(x: 70, y: 32)
        }
        .frame(width: 196, height: 124)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
    }

    private func bar(_ width: CGFloat, _ height: CGFloat, _ fill: Color) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(fill).frame(width: width, height: height)
    }
}
