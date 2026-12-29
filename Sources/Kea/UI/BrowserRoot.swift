import AppKit
import KeaCore
import SwiftUI
import WebKit

/// The colours of the window's own parts. In the default look they follow the open site all the way:
/// the ground, the panels, the cards over the page and the accent. With the panels closed the site
/// looks like an app of its own.
struct Chrome: Equatable {
    var ground: Color
    var ink: Color
    var scheme: ColorScheme?
    /// For main buttons and the loading line, and the text colour that reads on it.
    var accent: Color
    var accentInk: Color
    /// Set when the window follows the site: what cards and bars over the page are filled with.
    var surface: Color?
    /// The accent as a gradient (see `RGB.gradientStops`).
    var accentStops: [Color] = [.accentColor, .accentColor]
    /// The same gradient, made readable under `accentInk`. Kept for the window's own parts.
    var buttonStops: [Color] = [.accentColor, .accentColor]
    /// Main buttons, switches and pickers: one solid colour and the text on it. On a site, the site's own button.
    var button: Color = Chrome.usualButton.fill
    var buttonInk: Color = Chrome.usualButton.ink
    /// The Mac's accent as a main button, for windows that have no look of their own (Passwords, Settings).
    static let usualButton: (fill: Color, ink: Color) = {
        let made = (RGB(NSColor.controlAccentColor) ?? RGB(r: 0, g: 0.478, b: 1)).solidButton
        return (made.fill.color, made.ink.color)
    }()
    /// The site's own colour is known, so the window's glass takes it on.
    var followsSite = false

    @MainActor static func current(_ app: AppModel, browser: BrowserModel) -> Chrome {
        let theme = app.theme
        let pinned = RGB(css: theme.look.colors.toolbar)
        // Mail has no site behind it: the window keeps its own colours there.
        let tab = browser.inMail ? nil : browser.tab
        let palette = app.settings.matchSite ? tab.flatMap { $0.isStartPage || $0.loadError != nil ? nil : $0.site } : nil
        let usual = RGB(NSColor.controlAccentColor) ?? RGB(r: 0, g: 0.478, b: 1)
        // An accent picked in Looks wins over the look's and the site's.
        let chosen = RGB(css: app.settings.accentColor)
        let lookAccent = chosen ?? RGB(css: theme.look.colors.accent) ?? usual
        let button = lookAccent.buttonColors
        let accentInk = button.ink.color
        let stops = lookAccent.gradientStops.map(\.color)
        let plain = lookAccent.solidButton
        // Ghost Mode has a look of its own, so it is plain which window keeps nothing.
        if browser.ghost {
            let ground = RGB(r: 0.13, g: 0.12, b: 0.16)
            return Chrome(ground: ground.color, ink: .white, scheme: .dark, accent: chosen?.color ?? theme.accent, accentInk: accentInk,
                          accentStops: stops, buttonStops: button.stops.map(\.color), button: plain.fill.color, buttonInk: plain.ink.color)
        }
        // With the Glass look the window takes the site's brand colour, from its icon, when it has one.
        let brand = pinned == nil && theme.look.id == Look.glass.id && palette != nil ? tab?.brand : nil
        let brandGround = brand?.windowGround
        guard let rgb = pinned ?? brandGround?.fill ?? palette?.bar ?? RGB(css: theme.look.colors.ground) else {
            return Chrome(ground: theme.ground, ink: .primary, scheme: theme.scheme, accent: chosen?.color ?? theme.accent, accentInk: accentInk,
                          accentStops: stops, buttonStops: button.stops.map(\.color), button: plain.fill.color, buttonInk: plain.ink.color)
        }
        let light = brandGround?.lightText ?? rgb.prefersLightText
        var chrome = Chrome(ground: rgb.color, ink: light ? .white : .black, scheme: light ? .dark : .light,
                            accent: chosen?.color ?? theme.accent, accentInk: accentInk, accentStops: stops, buttonStops: button.stops.map(\.color),
                            button: plain.fill.color, buttonInk: plain.ink.color)
        // Only the default look goes all the way. Other looks keep their own accent and panels.
        if pinned == nil, let palette, theme.look.id == Look.glass.id {
            let accent = chosen ?? brand ?? palette.accent(usual: usual)
            chrome.accent = accent.color
            let siteButton = accent.buttonColors
            chrome.accentInk = siteButton.ink.color
            chrome.accentStops = accent.gradientStops.map(\.color)
            chrome.buttonStops = siteButton.stops.map(\.color)
            // Buttons look like the site's own: its button colour and the text it puts on it. A picked accent
            // stays on the window and side panel; on a site, buttons follow the site.
            if let fill = palette.button, fill.contrast(with: rgb) >= 1.35 || fill.isVivid {
                let ink = palette.buttonInk ?? fill.solidButton.ink
                let made: (fill: RGB, ink: RGB) = palette.buttonInk == nil ? fill.solidButton : (fill, ink)
                chrome.button = made.fill.color
                chrome.buttonInk = made.ink.color
            } else {
                let made = accent.solidButton
                chrome.button = made.fill.color
                chrome.buttonInk = made.ink.color
            }
            if let brandGround {
                // Panels on a brand-coloured window: a shade of the same colour.
                chrome.surface = brandGround.fill.mixed(with: brandGround.lightText ? RGB(r: 0, g: 0, b: 0) : RGB(r: 1, g: 1, b: 1), 0.18).color
            } else {
                chrome.surface = palette.surface.color
            }
            chrome.followsSite = true
        }
        return chrome
    }
}

extension EnvironmentValues {
    /// The window's own browser state. Each Kea window has one.
    @Entry var browser: BrowserModel = MainActor.assumeIsolated { AppModel.shared.mainBrowser }
    /// The tab a start page belongs to, so only the start page of the tab in use takes the typing focus.
    @Entry var startTab: String? = nil
    @Entry var chrome = Chrome(ground: .clear, ink: .primary, scheme: nil, accent: .accentColor, accentInk: .white)
}

struct BrowserRoot: View {
    @Environment(\.browser) private var browser
    private let app = AppModel.shared

    var body: some View {
        let theme = app.theme
        let chrome = Chrome.current(app, browser: browser)
        let left = browser.panel(browser.leftPanel)
        let right = browser.panel(browser.rightPanel)
        // The plugins you added, down the right edge. It counts as something open beside the page.
        let rail = app.railEntries
        let anyPanel = left != nil || right != nil || !rail.isEmpty
        // Each panel takes the width it was given, as far as the page's own minimum allows.
        let room = windowWidth - BrowserModel.pageMinWidth - (rail.isEmpty ? 0 : PluginRail.width)
        let leftWanted = left.map { browser.preferredWidth($0.0.id, $0.1) } ?? 0
        let rightWanted = right.map { browser.preferredWidth($0.0.id, $0.1) } ?? 0
        let leftWidth = left.map { max(browser.minWidth($0.1), min(leftWanted, room - rightWanted)) } ?? 0
        let rightWidth = right.map { max(browser.minWidth($0.1), min(rightWanted, room - leftWidth)) } ?? 0

        HStack(spacing: 0) {
            if let (item, spec) = left {
                SidePanel(id: item.id, pluginID: item.pluginID, spec: spec, onLeft: true,
                          width: leftWidth, maxWidth: min(BrowserModel.panelMaxWidth, room - rightWidth))
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            let topBars = theme.look.layout.tabs == "top" ? app.host.registry.panels(.topBar) : []
            // With nothing open beside it, the page is the whole window and the toolbar floats over it
            // as glass, like an app of its own. With panels open, the page is a card on the window's glass.
            let floating = theme.usesGlass && !anyPanel && topBars.isEmpty
            let strip = browser.stripHeight
            let lights = left == nil && !browser.isFullScreen
            let bottom = browser.bottomPanel.flatMap { id in app.host.registry.panels(.bottomPanel).first { $0.0.id == id } }
            ZStack(alignment: .top) {
                if browser.inMail {
                    // Mail takes the place of the toolbar and the page: its own band, its own card.
                    MailArea(lightsOverlap: lights)
                } else {
                VStack(spacing: 0) {
                    if !floating {
                        // In front of the page below it, whatever that page draws: a page that reaches up under
                        // the title bar (a fill does, by itself) must never take the top bar's clicks.
                        ToolbarStrip(lightsOverlap: lights).zIndex(1)
                        ForEach(topBars, id: \.0.id) { item, spec in
                            PanelContent(pluginID: item.pluginID, content: spec.content)
                                .frame(height: spec.size.map { CGFloat($0) })
                        }
                    }
                    // A new tab sits on the window itself, like the sidebar: no card around it.
                    // In split view each pane is a card of its own.
                    let card = anyPanel && !(browser.tab?.isStartPage ?? true) && browser.currentSplit == nil
                    PageArea(topInset: floating ? strip : 0)
                        .clipShape(RoundedRectangle(cornerRadius: card ? 12 : 0, style: .continuous))
                        .overlay {
                            if card {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(chrome.ink.opacity(0.1), lineWidth: 0.5)
                                    .allowsHitTesting(false)
                            }
                        }
                        .shadow(color: .black.opacity(card && theme.usesGlass ? 0.22 : 0), radius: 16, y: 6)
                        .padding(.leading, anyPanel && left == nil ? 8 : 0)
                        .padding(.trailing, anyPanel && right == nil && rail.isEmpty ? 8 : 0)
                        .padding(.bottom, anyPanel || bottom != nil ? 8 : 0)
                    if let (item, spec) = bottom {
                        BottomPanel(pluginID: item.pluginID, spec: spec)
                            .padding(.horizontal, 8)
                            .padding(.leading, left != nil ? -8 : 0)
                            .padding(.trailing, right != nil ? -8 : 0)
                            .padding(.bottom, 8)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                if floating {
                    if !(browser.tab?.isStartPage ?? true) { ScrollUnderBand(height: strip + 22) }
                    ToolbarStrip(lightsOverlap: lights)
                }
                }
            }
            if let (item, spec) = right {
                SidePanel(id: item.id, pluginID: item.pluginID, spec: spec, onLeft: false,
                          width: rightWidth, maxWidth: min(BrowserModel.panelMaxWidth, room - leftWidth))
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if !rail.isEmpty {
                PluginRail(entries: rail)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background {
            // Glass looks: the desktop shows through, tinted with the site's colour.
            // Looks with their own panel colour: a solid ground.
            ZStack {
                if theme.usesGlass, chrome.followsSite {
                    // Following the site: the window is the site's own colour, exactly, so page and
                    // window read as one. The toolbar islands and cards stay glass.
                    chrome.ground
                } else if theme.usesGlass {
                    let dark = (chrome.scheme ?? theme.scheme ?? systemScheme) == .dark
                    WindowGlass(dark: dark)
                    // Smoked glass, as in the design: half a layer of deep grey (dark) or white (light).
                    // The desktop shows through, blurred.
                    (dark ? Color(.sRGB, red: 16 / 255, green: 20 / 255, blue: 24 / 255) : Color.white)
                        .opacity(0.15 + app.settings.glassAmount * 0.7)
                } else {
                    chrome.ground
                }
            }
        }
        .ignoresSafeArea()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        // A file dropped anywhere on the window opens in a tab. Places with a use of their own for a
        // dropped file (the Assistant, the Board, a page with an upload area) come first.
        .onDrop(of: [.fileURL], isTargeted: nil) { FileDrop.take($0, in: browser) }
        // The page of a tab you point at in the sidebar, beside the row.
        .overlay { TabPeekLayer() }
        // New mail while Kea is in front: a card under the Mail button.
        .overlayPreferenceValue(MailButtonPlace.self) { place in
            MailNoticeLayer(place: place).environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
        }
        // What a plugin on the rail is, beside its icon.
        .overlay { RailPeekLayer().environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme) }
        // ⌘K sits over everything, the toolbar too, on a dimmed and blurred window.
        .overlay {
            if browser.commandBarOpen, app.host.registry.panels(.pageLayer).contains(where: { $0.1.content == .native("command-bar") }) {
                ZStack(alignment: .top) {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                        .overlay(Color.black.opacity(0.28))
                        .contentShape(Rectangle())
                        .onTapGesture { browser.commandBarOpen = false }
                        .transition(.opacity)
                    CommandBar()
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .padding(.top, 10)
                        .transition(.scale(scale: 0.96, anchor: .top).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        // Looks: a glass sheet over the dimmed window.
        .overlay {
            if browser.looksOpen {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                        .overlay(Color.black.opacity(0.28))
                        .contentShape(Rectangle())
                        .onTapGesture { browser.looksOpen = false }
                        .transition(.opacity)
                    LooksSheet()
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .transition(.scale(scale: 0.96).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        // History: a glass sheet over the dimmed window.
        .overlay {
            if browser.historyOpen {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                        .overlay(Color.black.opacity(0.28))
                        .contentShape(Rectangle())
                        .onTapGesture { browser.historyOpen = false }
                        .transition(.opacity)
                    HistorySheet()
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .padding(.vertical, 40)
                        .transition(.scale(scale: 0.96).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        // ⇧Tab: recent tabs, while ⇧ is held.
        .overlay {
            TabSwitcherView()
                .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
        }
        // Import from Another Browser: a sheet over the dimmed window.
        .overlay {
            if browser.importOpen {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                        .overlay(Color.black.opacity(0.28))
                        .contentShape(Rectangle())
                        .transition(.opacity)
                    ImportSheet()
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .transition(.scale(scale: 0.96).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        // Clear Browsing Data: a small sheet over the dimmed window.
        .overlay {
            if browser.clearDataOpen {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                        .overlay(Color.black.opacity(0.28))
                        .contentShape(Rectangle())
                        .onTapGesture { browser.clearDataOpen = false }
                        .transition(.opacity)
                    ClearDataSheet()
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .transition(.scale(scale: 0.96).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        // Which board a new clip goes on: a short list under the toolbar.
        .overlay(alignment: .top) {
            if let pick = browser.boardPick {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { browser.finishPick(nil) }
                    BoardPickCard(pick: pick)
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .padding(.top, 58)
                        .transition(.scale(scale: 0.96, anchor: .top).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        .modifier(SidebarAlerts())
        // The Board of this desk.
        .overlay {
            if browser.boardOpen {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                        .overlay(Color.black.opacity(0.28))
                        .contentShape(Rectangle())
                        .onTapGesture { browser.boardOpen = false }
                        .transition(.opacity)
                    BoardSheet()
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .transition(.scale(scale: 0.97).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        // One post for every site.
        .overlay {
            if browser.postOnceOpen {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                        .overlay(Color.black.opacity(0.28))
                        .contentShape(Rectangle())
                        .onTapGesture { browser.postOnceOpen = false }
                        .transition(.opacity)
                    PostOnceSheet()
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .transition(.scale(scale: 0.97).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        // A site as its own app.
        .overlay {
            if browser.makingApp {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                        .overlay(Color.black.opacity(0.28))
                        .contentShape(Rectangle())
                        .onTapGesture { browser.makingApp = false }
                        .transition(.opacity)
                    OpenAsAppSheet()
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .transition(.scale(scale: 0.97).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        // The page at every size.
        .overlay {
            if let sizes = browser.allSizes {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                        .overlay(Color.black.opacity(0.28))
                        .contentShape(Rectangle())
                        .transition(.opacity)
                    AllSizesSheet(model: sizes)
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .transition(.scale(scale: 0.97).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        // Colours pulled from the page.
        .overlay {
            if let palette = browser.palette {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                        .overlay(Color.black.opacity(0.28))
                        .contentShape(Rectangle())
                        .onTapGesture { browser.palette = nil }
                        .transition(.opacity)
                    PaletteSheet(palette: palette)
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .transition(.scale(scale: 0.96).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        // Making or changing a routine.
        .overlay {
            if let routine = app.routines.editing {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.55)
                        .overlay(Color.black.opacity(0.28))
                        .contentShape(Rectangle())
                        .onTapGesture { app.routines.editing = nil }
                        .transition(.opacity)
                    RoutineSheet(routine: routine)
                        .id(routine.id)
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .transition(.scale(scale: 0.96).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        // A sheet a plugin opened.
        .overlay {
            PluginSheetLayer()
                .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
        }
        // A screenshot being marked up: over the whole window.
        .overlay {
            if let shot = browser.shot {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.6)
                        .overlay(Color.black.opacity(0.32))
                        .transition(.opacity)
                    ShotEditor(shot: shot)
                        .environment(\.colorScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
                        .transition(.scale(scale: 0.97).combined(with: .opacity))
                }
                .ignoresSafeArea()
            }
        }
        .animation(theme.spring, value: browser.shot == nil)
        .animation(theme.spring, value: browser.looksOpen)
        .animation(theme.spring, value: browser.historyOpen)
        .animation(theme.spring, value: browser.clearDataOpen)
        .animation(theme.spring, value: browser.importOpen)
        .animation(theme.spring, value: browser.bottomPanel)
        .animation(theme.spring, value: app.routines.editing == nil)
        .animation(theme.spring, value: browser.palette == nil)
        .animation(theme.spring, value: browser.allSizes == nil)
        .animation(theme.spring, value: browser.boardOpen)
        .animation(theme.spring, value: browser.boardPick?.id)
        .animation(theme.spring, value: browser.postOnceOpen)
        .animation(theme.spring, value: browser.makingApp)
        .animation(theme.spring, value: browser.commandBarOpen)
        .environment(\.theme, theme)
        .environment(\.chrome, chrome)
        // Over the page, cards follow the site too when the window does. If not, the look or the Mac decides.
        .environment(\.baseScheme, (chrome.surface != nil ? chrome.scheme : nil) ?? theme.scheme ?? systemScheme)
        .environment(\.colorScheme, chrome.scheme ?? theme.scheme ?? systemScheme)
        .tint(chrome.button)
        .animation(theme.spring, value: browser.leftPanel)
        .animation(theme.spring, value: browser.rightPanel)
        .animation(theme.spring, value: rail.isEmpty)
        .animation(.easeInOut(duration: 0.35), value: chrome)
        .animation(theme.spring, value: theme)
        .onChange(of: browser.tab?.title, initial: true) { _, title in browser.window?.title = title ?? AppInfo.name }
        .onChange(of: theme.look.layout) { _, _ in browser.settlePanels() }
        .onChange(of: app.host.registry.panels(.sidePanel).map(\.0.id)) { _, ids in
            // A plugin with an open panel was switched off.
            if let id = browser.leftPanel, !ids.contains(id) { browser.leftPanel = nil }
            if let id = browser.rightPanel, !ids.contains(id) { browser.rightPanel = nil }
        }
    }

    @Environment(\.colorScheme) private var systemScheme
    @State private var windowWidth: CGFloat = 1280
}

// MARK: - Side panels

struct SidePanel: View {
    @Environment(\.browser) private var browser
    let id: String
    let pluginID: String
    let spec: PanelSpec
    let onLeft: Bool
    let width: CGFloat
    let maxWidth: CGFloat
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.baseScheme) private var baseScheme
    @State private var dragStart: CGFloat?

    var body: some View {
        // A side panel sits flat on the window, edge to edge: no floating box, no outline.
        // In the Apple look it shares the window's ground. A look can give panels their own colour.
        let own = RGB(css: theme.look.colors.panel)
        let underWindowButtons = onLeft && !browser.isFullScreen
        let minWidth = browser.minWidth(spec)
        // The Desk sidebar's own button sits beside the window buttons while it is open.
        let holdsToggle = onLeft && id == Builtins.sidebarPanel
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                Color.clear.background(WindowDragArea())
                if holdsToggle {
                    let ink = (own == nil ? chrome.ink : theme.ink).opacity(0.86)
                    HStack(spacing: 0) {
                        SidebarToggle(tint: ink)
                        Spacer(minLength: 4)
                        // Mail is not a desk: its button sits up here, at the far end of the sidebar's top.
                        MailButton(tint: ink)
                    }
                    .padding(.leading, underWindowButtons ? browser.windowButtonsRoom : 10)
                    .padding(.trailing, 12)
                }
            }
            .frame(height: underWindowButtons || holdsToggle ? browser.stripHeight : 6)
            PanelContent(pluginID: pluginID, content: spec.content, panelID: id, onLeft: onLeft)
        }
        .frame(width: width)
        // The top of a panel is title bar: an empty part of it moves the window, like the top strip beside it.
        .background(alignment: .top) { WindowDragArea().frame(height: browser.stripHeight) }
        // Nothing in a panel draws over the page, however wide it wants to be.
        .clipped()
        .frame(maxHeight: .infinity)
        .background(own?.color ?? .clear)
        .environment(\.colorScheme, own == nil ? (chrome.scheme ?? baseScheme) : baseScheme)
        // The edge next to the page drags to resize, like a Finder sidebar. Double-click puts it back.
        .overlay(alignment: onLeft ? .trailing : .leading) {
            PanelResizeHandle(onLeft: onLeft, canGrow: width < maxWidth - 0.5, canShrink: width > minWidth + 0.5,
                              begin: { dragStart = width },
                              drag: { moved in
                                  guard let start = dragStart else { return }
                                  let wanted = start + (onLeft ? moved : -moved)
                                  browser.panelWidths[id] = min(max(wanted, minWidth), max(maxWidth, minWidth)).rounded()
                              },
                              end: { dragStart = nil; app.save() },
                              reset: {
                                  withAnimation(theme.spring) { _ = browser.panelWidths.removeValue(forKey: id) }
                                  app.save()
                              })
                .frame(width: 6)
                .padding(.top, browser.stripHeight)
                .help("Drag to resize. Double-click for the usual width.")
        }
    }
}

/// A thin strip on a panel's inner edge. It shows the resize pointer and reports how far the mouse moved.
/// Built in AppKit so the drag never moves the window and the pointer stays put while dragging.
struct PanelResizeHandle: NSViewRepresentable {
    let onLeft: Bool
    let canGrow: Bool
    let canShrink: Bool
    let begin: () -> Void
    let drag: (CGFloat) -> Void
    let end: () -> Void
    let reset: () -> Void

    final class HandleView: NSView {
        var handle: PanelResizeHandle?
        private var startX: CGFloat?

        override var mouseDownCanMoveWindow: Bool { false }
        /// Like a window's own edges, it drags even while the window is behind another one.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// At a limit the arrow points only the way the panel can still go, as Finder does.
        var cursor: NSCursor {
            guard let handle else { return .columnResize }
            let growsRight = handle.onLeft
            switch (handle.canGrow, handle.canShrink) {
            case (true, false): return .columnResize(directions: growsRight ? .right : .left)
            case (false, true): return .columnResize(directions: growsRight ? .left : .right)
            default: return .columnResize
            }
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }

        // Window points: the window stays still while the edge is dragged.
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { handle?.reset(); return }
            startX = event.locationInWindow.x
            handle?.begin()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startX else { return }
            handle?.drag(event.locationInWindow.x - startX)
            cursor.set()
        }

        override func mouseUp(with event: NSEvent) {
            guard startX != nil else { return }
            startX = nil
            handle?.end()
            window?.invalidateCursorRects(for: self)
        }
    }

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.handle = self
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) {
        let changed = view.handle.map { $0.canGrow != canGrow || $0.canShrink != canShrink } ?? true
        view.handle = self
        if changed { view.window?.invalidateCursorRects(for: view) }
    }
}

/// Draws what a plugin put in a slot: a part that ships in the app, or a tree a script described.
struct PanelContent: View {
    let pluginID: String
    let content: ViewContent
    var panelID = ""
    var onLeft = true

    var body: some View {
        switch content {
        case .native("desk"): DeskSidebar(onLeft: onLeft)
        case .native("assistant"): AssistantPanel(panelID: panelID)
        case .native("tab-strip"): TabStrip()
        case .native("start"): StartPage()
        case .native("clips"): ClipsSection()
        case .native("bookmarks"): BookmarksSection()
        case .native("routines"): RoutinesSection()
        case .native("other-macs"): OtherMacsSection()
        case .native("local-servers"): LocalServersSection()
        case .native("watchers"): WatchersSection()
        case .native("video-notes"): VideoNotesPanel(panelID: panelID)
        case .native("mail-site"): MailSitePanel()
        case .native("mail"): MailSection()
        case .native(let name): Text("Missing part: \(name)").foregroundStyle(.secondary)
        case .tree(let node):
            ScrollView { NodeView(node: node, pluginID: pluginID).padding(12).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }
}

// MARK: - The page

/// Holds the web view of the open tab. Web views of other tabs stay alive off screen.
struct WebContainer: NSViewRepresentable {
    let tab: WebTab?
    let browser: BrowserModel
    /// How much of the page's top sits under a floating toolbar. The page lays out below it and
    /// scrolls under it.
    var topInset: CGFloat = 0
    /// The window's first page holds the agents' stage. Other panes of a split view do not.
    var isMain = true
    /// A click anywhere in the page, for split view to know which pane you are in.
    var onClick: (() -> Void)?

    func makeNSView(context: Context) -> NSView {
        let root = NSView()
        root.wantsLayer = true
        // Behind the page and out of sight: the agents' tab while you are on another desk.
        let stage = StageView(frame: root.bounds)
        stage.autoresizingMask = [.width, .height]
        stage.wantsLayer = true
        stage.alphaValue = 0
        let page = NSView(frame: root.bounds)
        page.autoresizingMask = [.width, .height]
        page.wantsLayer = true
        root.addSubview(stage)
        root.addSubview(page)
        if isMain { browser.stageHost = stage }
        if onClick != nil {
            let coordinator = context.coordinator
            coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak root] event in
                if let root, event.window === root.window, root.bounds.contains(root.convert(event.locationInWindow, from: nil)) {
                    coordinator.onClick?()
                }
                return event
            }
        }
        return root
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Remembers the tab this window shows, to let go of it when the window moves on.
    @MainActor final class Coordinator {
        weak var shown: WebTab?
        var onClick: (() -> Void)?
        var monitor: Any?
        func release(_ me: ObjectIdentifier) {
            if let shown, shown.shownBy == me { shown.shownBy = nil }
            shown = nil
        }
    }

    static func dismantleNSView(_ root: NSView, coordinator: Coordinator) {
        if let shown = coordinator.shown { shown.shownBy = nil }
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        coordinator.monitor = nil
    }

    /// Never takes your clicks: only an agent's events reach the page in it.
    final class StageView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func updateNSView(_ root: NSView, context: Context) {
        context.coordinator.onClick = onClick
        guard root.subviews.count == 2 else { return }
        let container = root.subviews[1]
        // A new tab shows Kea's start screen on the window, so its empty page stays out of sight.
        container.isHidden = tab?.isStartPage ?? true
        let me = ObjectIdentifier(browser)
        // Another window has this tab: leave it there until the user asks for it here.
        if let tab, let owner = tab.shownBy, owner != me {
            for sub in container.subviews { sub.removeFromSuperview() }
            if context.coordinator.shown !== tab { context.coordinator.release(me) }
            context.coordinator.shown = nil
            return
        }
        let wanted = tab?.host
        if context.coordinator.shown !== tab { context.coordinator.release(me) }
        context.coordinator.shown = tab
        if let tab, tab.shownBy != me { tab.shownBy = me }
        for sub in container.subviews where sub !== wanted { sub.removeFromSuperview() }
        if let wanted, wanted.superview !== container {
            wanted.frame = container.bounds
            wanted.autoresizingMask = [.width, .height]
            container.addSubview(wanted)
        }
        if let page = tab?.webView, page.obscuredContentInsets.top != topInset {
            page.obscuredContentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
        }
    }
}

/// Over the top of a full-window page: the page blurs and fades into the window's colour as it
/// scrolls under the floating toolbar.
struct ScrollUnderBand: View {
    let height: CGFloat
    @Environment(\.chrome) private var chrome

    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay(LinearGradient(stops: [.init(color: chrome.ground.opacity(0.62), location: 0),
                                            .init(color: chrome.ground.opacity(0.45), location: 0.45),
                                            .init(color: chrome.ground.opacity(0), location: 1)],
                                    startPoint: .top, endPoint: .bottom))
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.55),
                                         .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .frame(height: height)
            .allowsHitTesting(false)
    }
}

/// A panel under the page, like Dev View: a glass card. Drag its top edge to change its height.
struct BottomPanel: View {
    @Environment(\.browser) private var browser
    let pluginID: String
    let spec: PanelSpec
    private let app = AppModel.shared
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @State private var startHeight: CGFloat?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        PanelContent(pluginID: pluginID, content: spec.content)
            .frame(maxWidth: .infinity)
            .frame(height: browser.bottomHeight)
            .foregroundStyle(theme.ink)
            .glassBehind(.regular.tint((chrome.surface ?? theme.panel).opacity(0.5)), in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(chrome.ink.opacity(0.1), lineWidth: 0.5).allowsHitTesting(false))
            .overlay(alignment: .top) {
                // The top edge: drag to make the panel taller or shorter.
                Color.clear.frame(height: 6).contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            let start = startHeight ?? browser.bottomHeight
                            startHeight = start
                            browser.bottomHeight = min(max(start - value.translation.height, 120), 640)
                        }
                        .onEnded { _ in startHeight = nil })
                    .offset(y: -3)
            }
    }
}

struct PageArea: View {
    @Environment(\.browser) private var browser
    var topInset: CGFloat = 0
    private let app = AppModel.shared
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme
    @Environment(\.baseScheme) private var baseScheme

    var body: some View {
        let tab = browser.tab
        let agents = app.agents
        let layers = app.host.registry.panels(.pageLayer)

        ZStack {
            if let split = browser.currentSplit {
                SplitArea(split: split, topInset: topInset)
            } else {
                WebContainer(tab: tab, browser: browser, topInset: topInset)
            }
            if browser.currentSplit != nil {
                // Each pane shows its own start page or error.
            } else if let tab, let owner = tab.shownBy, owner != ObjectIdentifier(browser), !tab.isStartPage {
                // The page is on screen in another window.
                VStack(spacing: 10) {
                    Image(systemName: "macwindow.on.rectangle").font(.system(size: 30, weight: .light)).foregroundStyle(theme.ink.opacity(0.4))
                    Text("Open in another window").font(theme.font(2, weight: .semibold)).foregroundStyle(theme.ink.opacity(0.75))
                    Text(tab.title).font(theme.font()).foregroundStyle(theme.ink.opacity(0.5)).lineLimit(1).frame(maxWidth: 360)
                    Button("Show It Here") { tab.shownBy = ObjectIdentifier(browser) }
                        .buttonStyle(BarButtonStyle(main: true))
                        .padding(.top, 4)
                }
                .padding(.top, topInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let page = tab?.pluginPage {
                // A page a plugin drew: on the window itself, like a new tab.
                PluginPageView(id: page, tab: tab, topInset: topInset).id(page)
            } else if tab?.isStartPage ?? true {
                // A new tab, and a desk with no tab open: the start page. What you type there opens in a tab.
                if let (item, spec) = app.host.registry.panels(.startPage).last {
                    PanelContent(pluginID: item.pluginID, content: spec.content)
                        .environment(\.startTab, tab?.id)
                        .id(tab?.id ?? "none-" + browser.deskID)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, topInset)
                        .contentShape(Rectangle())
                        // There at once, as a web page is. When the window's colours changed with it (from a site's to
                        // its own), it faded in with them, and its glass held up the sidebar's slide.
                        .transition(.identity)
                        .transaction(value: chrome) { $0.animation = nil }
                }
            } else if let tab, let error = tab.loadError {
                LoadErrorPage(tab: tab, message: error).padding(.top, topInset)
            } else if let tab, tab.stopped {
                LoadErrorPage(tab: tab, message: LoadErrorPage.stoppedText, title: "This page keeps stopping", symbol: "exclamationmark.triangle.fill")
                    .padding(.top, topInset)
            } else if let tab, let pdf = tab.pdf {
                PDFEditorView(model: pdf)
                    .padding(.top, topInset)
                    .id(ObjectIdentifier(pdf))
                    .transition(.opacity)
            } else if let tab, let file = tab.fileShown {
                FilePageView(file: file)
                    .padding(.top, topInset)
                    .id(file)
            }

            if let cursor = agents.cursor, agents.session != nil, !agents.inBackground {
                AgentCursor(clicks: agents.clickCount)
                    .position(x: cursor.x, y: cursor.y)
                    .animation(.spring(response: 0.26, dampingFraction: 0.9), value: cursor)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // Cards a script plugin put over the page sit in the bottom corner.
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(layers.filter { if case .tree = $0.1.content { return true }; return false }, id: \.0.id) { item, spec in
                    if case .tree(let node) = spec.content {
                        NodeView(node: node, pluginID: item.pluginID)
                            .padding(12)
                            .frame(maxWidth: 300, alignment: .leading)
                            .panelSurface(radius: 12)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(14)

            BottomBars()
                .padding(.bottom, tab?.inspectorBottom ?? 0)
                .animation(.snappy(duration: 0.2), value: tab?.inspectorBottom)

            if browser.inspecting, tab?.url != nil {
                InspectLayer(topInset: topInset)
                    .transition(.opacity)
            }

            if browser.circling, tab?.url != nil {
                CircleLayer(topInset: topInset)
                    .transition(.opacity)
            }

            if browser.findOpen, !browser.find.marks.isEmpty, browser.currentSplit == nil {
                FindMarks()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, topInset)
                    .transition(.opacity)
            }

            if browser.findOpen, layers.contains(where: { $0.1.content == .native("find-bar") }), tab != nil {
                FindBar()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(12)
                    .padding(.top, topInset)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

        }
        .overlay(alignment: .top) { if browser.currentSplit == nil { LoadingLine(tab: tab).padding(.top, topInset) } }
        // After you sign in: save the password?
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 8) {
                SaveLoginBar()
                PDFOfferBar()
            }
            .padding(.top, topInset + 10).padding(.trailing, 12)
            .animation(theme.spring, value: tab?.isPDF)
        }
        .environment(\.colorScheme, baseScheme)
        .animation(theme.spring, value: browser.findOpen)
        .animation(.easeOut(duration: 0.2), value: agents.session)
        .onChange(of: browser.tab?.id) {
            browser.circling = false
            // Also when the tab closed or the desk changed: the bar was for the page before.
            browser.findOpen = false
            if browser.inspecting { browser.stopInspect() }
        }
    }
}

/// A thin line under the toolbar while a page loads.
struct LoadingLine: View {
    let tab: WebTab?
    @Environment(\.chrome) private var chrome

    var body: some View {
        GeometryReader { geo in
            let loading = tab?.isLoading ?? false
            Rectangle()
                .fill(chrome.accentGradient)
                .frame(width: geo.size.width * (loading ? max(tab?.progress ?? 0, 0.08) : 1), height: 2)
                .opacity(loading ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: tab?.progress)
                .animation(.easeOut(duration: 0.3), value: loading)
        }
        .frame(height: 2)
        .allowsHitTesting(false)
    }
}

struct LoadErrorPage: View {
    let tab: WebTab
    let message: String
    var title = "This page did not open"
    var symbol = "wifi.exclamationmark"
    @Environment(\.theme) private var theme

    static let stoppedText = "It stopped working twice in a row. It may be too heavy for the memory that is free right now, or the page itself has a fault."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(theme.ink2)
            Text(title).font(theme.font(7, weight: .semibold, title: true)).foregroundStyle(theme.ink)
            Text(message).font(theme.font()).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let url = tab.url { Text(url.absoluteString).font(theme.font(-1)).foregroundStyle(theme.ink2).lineLimit(2).textSelection(.enabled) }
            Button("Try Again") { tab.reload() }.buttonStyle(BarButtonStyle(main: true)).padding(.top, 6)
        }
        .frame(maxWidth: 420, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The fill stays inside the page. Left to itself it also spreads up under the title bar, where
        // nothing shows it (the page is clipped) but it still takes every click meant for the top bar.
        .background(theme.ground, ignoresSafeAreaEdges: [])
    }
}

/// The arrow's outline, tip at the top left, in a 26 × 34 box.
struct ArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 26, sy = rect.height / 34
        var path = Path()
        for (i, p) in [(3, 2), (3, 27.6), (9, 21.8), (13.2, 31.4), (17.3, 29.7), (13.2, 20.3), (21.3, 20.3)].enumerated() {
            let point = CGPoint(x: rect.minX + p.0 * sx, y: rect.minY + p.1 * sy)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// The agent's own pointer, so the user can see where it is about to click: the usual arrow, in
/// frosted glass tinted with the accent. It presses down on each click and a gradient ring spreads.
struct AgentCursor: View {
    let clicks: Int
    @Environment(\.chrome) private var chrome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ring = false
    @State private var pressed = false

    private let size = CGSize(width: 20, height: 26.2)

    var body: some View {
        let shape = ArrowShape()
        let stops = chrome.accentStops
        ZStack(alignment: .topLeading) {
            // The tap ring, centred on the tip.
            Circle()
                .strokeBorder(chrome.accentGradient, lineWidth: 2.5)
                .frame(width: 30, height: 30)
                .scaleEffect(ring ? 1.15 : 0.5)
                .opacity(ring ? 0 : 1)
                .offset(x: -15, y: -15)
            ZStack(alignment: .topLeading) {
                shape.fill(.black.opacity(0.3)).blur(radius: 1.4).offset(x: 0.8, y: 2)
                // Glass: what is under it, blurred, then a tint from white to the accent.
                Rectangle().fill(.ultraThinMaterial).clipShape(shape)
                shape.fill(LinearGradient(stops: [.init(color: .white.opacity(0.92), location: 0),
                                                  .init(color: (stops.first ?? .white).opacity(0.8), location: 0.4),
                                                  .init(color: (stops.dropFirst().first ?? .blue).opacity(0.76), location: 0.7),
                                                  .init(color: (stops.last ?? .indigo).opacity(0.84), location: 1)],
                                          startPoint: UnitPoint(x: 0.1, y: 0), endPoint: UnitPoint(x: 0.7, y: 1)))
                // A dark edge so it shows on light pages, and a bright rim inside it.
                shape.stroke(LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.25)], startPoint: .top, endPoint: .bottom), lineWidth: 3)
                    .clipShape(shape)
                shape.stroke(Color(.sRGB, red: 16 / 255, green: 26 / 255, blue: 60 / 255).opacity(0.6), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
            }
            .frame(width: size.width, height: size.height)
            .offset(x: -size.width * 3 / 26, y: -size.height * 2 / 34)
            .scaleEffect(pressed ? 0.84 : 1, anchor: UnitPoint(x: 3 / 26, y: 2 / 34))
        }
        .frame(width: 1, height: 1, alignment: .topLeading)
        .onChange(of: clicks) { _, _ in
            guard !reduceMotion else { return }
            ring = false
            withAnimation(.easeOut(duration: 0.5)) { ring = true }
            withAnimation(.spring(response: 0.12, dampingFraction: 0.7)) { pressed = true }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 130_000_000)
                withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { pressed = false }
            }
        }
        .onAppear { ring = true }
    }
}
