import KeaCore
import SwiftUI

/// Calls back into a script plugin: a button's onTap, a field's onSubmit, a board's onMove.
@MainActor
enum PluginCall {
    static func run(_ pluginID: String, _ handler: String?, _ args: [JSONValue] = []) {
        guard let handler, !handler.isEmpty else { return }
        // Parts the Assistant drew in the chat are no plugin's: their presses go to the chat.
        if pluginID.hasPrefix(ChatParts.owner) {
            if let entry = Int(pluginID.dropFirst(ChatParts.owner.count)) { AppModel.shared.assistant.partEvent(entry: entry, handler: handler, args: args) }
            return
        }
        AppModel.shared.host.invoke(pluginID: pluginID, handler: handler, args: args)
    }
}

/// The colour names a plugin may use. Apple's own system colours, so they sit right in light and dark.
enum PartColor {
    static func named(_ name: String?) -> Color? {
        switch name {
        case "red": Color(nsColor: .systemRed)
        case "orange": Color(nsColor: .systemOrange)
        case "yellow": Color(nsColor: .systemYellow)
        case "green": Color(nsColor: .systemGreen)
        case "mint": Color(nsColor: .systemMint)
        case "teal": Color(nsColor: .systemTeal)
        case "blue": Color(nsColor: .systemBlue)
        case "indigo": Color(nsColor: .systemIndigo)
        case "purple": Color(nsColor: .systemPurple)
        case "pink": Color(nsColor: .systemPink)
        case "brown": Color(nsColor: .systemBrown)
        case "gray", "grey": Color(nsColor: .systemGray)
        default: nil
        }
    }

    static let series: [Color] = ["blue", "green", "orange", "purple", "pink", "teal", "yellow", "red"].compactMap(named)
}

/// The children of a part. Each keeps its name from one drawing to the next (its own `id`, else its place),
/// so a row that moves slides there and keeps what was typed in it.
struct NodeChildren: View {
    let nodes: [ViewNode]
    let pluginID: String

    var body: some View {
        let keys = ViewNode.keys(for: nodes)
        ForEach(Array(zip(keys, nodes)), id: \.0) { _, child in NodeView(node: child, pluginID: pluginID) }
    }
}

/// Draws the native parts a script plugin described. The plugin never draws anything itself.
extension EnvironmentValues {
    /// Parts drawn in a narrow place (the chat): headings come a size down.
    @Entry var partsCompact = false
}

struct NodeView: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme
    @Environment(\.partsCompact) private var compact

    private func call(_ key: String, _ args: [JSONValue] = []) { PluginCall.run(pluginID, node.string(key), args) }

    private var children: NodeChildren { NodeChildren(nodes: node.children, pluginID: pluginID) }

    var body: some View {
        part
            .modifier(NodeFrame(node: node))
            .modifier(NodeExtras(node: node, pluginID: pluginID))
    }

    @ViewBuilder private var part: some View {
        switch node.type {
        case "vstack", "list", "hstack", "scroll", "grid", "section", "card", "header", "disclosure":
            layout
        case "text", "label", "symbol", "image", "tag", "stat", "empty", "progress", "divider", "spacer", "chart", "table":
            shown
        case "board":
            BoardView(node: node, pluginID: pluginID)
        case "sortable":
            SortableView(node: node, pluginID: pluginID)
        case "chat":
            PartChat(node: node, pluginID: pluginID)
        default:
            control
        }
    }

    // MARK: Layout

    @ViewBuilder private var layout: some View {
        switch node.type {
        case "vstack", "list":
            let align = node.string("align")
            VStack(alignment: align == "center" ? .center : align == "trailing" ? .trailing : .leading,
                   spacing: CGFloat(node.number("spacing") ?? (node.type == "list" ? 1 : 8))) { children }
                .frame(maxWidth: .infinity, alignment: align == "center" ? .center : align == "trailing" ? .trailing : .leading)
        case "hstack":
            let align = node.string("align")
            HStack(alignment: align == "top" ? .top : align == "bottom" ? .bottom : .center,
                   spacing: CGFloat(node.number("spacing") ?? 8)) { children }
        case "scroll":
            if node.string("axis") == "horizontal" {
                ScrollView(.horizontal) { HStack(alignment: .top, spacing: CGFloat(node.number("spacing") ?? 8)) { children } }
            } else {
                ScrollView { VStack(alignment: .leading, spacing: CGFloat(node.number("spacing") ?? 8)) { children }.frame(maxWidth: .infinity, alignment: .leading) }
            }
        case "grid":
            let gap = CGFloat(node.number("spacing") ?? 10)
            let columns: [GridItem] = node.number("columns").map { Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .topLeading), count: max(1, min(12, Int($0)))) }
                ?? [GridItem(.adaptive(minimum: CGFloat(node.number("minWidth") ?? 160)), spacing: gap, alignment: .topLeading)]
            LazyVGrid(columns: columns, alignment: .leading, spacing: gap) { children }
        case "section":
            VStack(alignment: .leading, spacing: 6) {
                if let title = node.string("title") { Text(title).font(theme.font(-2, weight: .semibold)).foregroundStyle(theme.ink2) }
                children
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case "card":
            PartCard(node: node, pluginID: pluginID)
        case "header":
            HStack(alignment: .center, spacing: 10) {
                if let symbol = node.string("symbol") {
                    Image(systemName: Symbol.filled(symbol)).font(.system(size: compact ? 15 : 20, weight: .medium)).foregroundStyle(theme.ink)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.string("title") ?? "").font(theme.font(compact ? 2 : 7, weight: .semibold, title: !compact)).foregroundStyle(theme.ink).lineLimit(1)
                    if let subtitle = node.string("subtitle") { Text(subtitle).font(theme.font(-1)).foregroundStyle(theme.ink2).lineLimit(1) }
                }
                Spacer(minLength: 12)
                HStack(spacing: 8) { children }
            }
        default:
            PartDisclosure(node: node, pluginID: pluginID)
        }
    }

    // MARK: Things to show

    @ViewBuilder private var shown: some View {
        switch node.type {
        case "text":
            PartText(node: node)
        case "label":
            Label { Text(node.string("text") ?? "").font(theme.font()) } icon: { Image(systemName: Symbol.filled(node.string("symbol") ?? "circle")) }
                .foregroundStyle(color(node.string("color")))
        case "symbol":
            Image(systemName: node.string("name") ?? "circle")
                .font(.system(size: CGFloat(node.number("size") ?? Double(theme.size + 1))))
                .foregroundStyle(color(node.string("color")))
        case "image":
            PartImage(node: node, pluginID: pluginID)
        case "tag":
            PartTag(text: node.string("text") ?? "", color: PartColor.named(node.string("color")))
        case "stat":
            PartStat(node: node)
        case "empty":
            PartEmpty(node: node, pluginID: pluginID)
        case "progress":
            VStack(alignment: .leading, spacing: 4) {
                if let title = node.string("title") { Text(title).font(theme.font(-2)).foregroundStyle(theme.ink2) }
                ProgressView(value: min(max(node.number("value") ?? 0, 0), 1)).progressViewStyle(.linear)
            }
        case "divider":
            Rectangle().fill(theme.ink.opacity(0.08)).frame(height: 1)
        case "spacer":
            Spacer(minLength: 0)
        case "chart":
            PartChart(node: node)
        default:
            PartTable(node: node, pluginID: pluginID)
        }
    }

    // MARK: Things to press and change

    @ViewBuilder private var control: some View {
        switch node.type {
        case "button":
            PartButton(node: node, pluginID: pluginID)
        case "row":
            Button { call("onTap") } label: {
                HStack(spacing: 8) {
                    if let symbol = node.string("symbol") { Image(systemName: Symbol.filled(symbol)).frame(width: 14).foregroundStyle(theme.ink2) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(node.string("title") ?? "").font(theme.font()).foregroundStyle(theme.ink).lineLimit(1)
                        if let subtitle = node.string("subtitle") {
                            Text(subtitle).font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if let trailing = node.string("trailing") {
                        Text(trailing).font(theme.font(-1)).foregroundStyle(theme.ink2).lineLimit(1).monospacedDigit()
                    }
                }
                .padding(.vertical, node.string("subtitle") == nil ? 0 : 4)
            }
            .buttonStyle(RowButtonStyle(selected: node.bool("selected") ?? false))
        case "field":
            PartField(node: node, pluginID: pluginID)
        case "textarea":
            PartTextArea(node: node, pluginID: pluginID)
        case "toggle":
            // The words lead and the switch sits at the far end of the row, as in System Settings.
            Toggle(isOn: Binding(get: { node.bool("value") ?? false }, set: { call("onChange", [.bool($0)]) })) {
                Text(node.string("title") ?? "").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small).font(theme.font()).foregroundStyle(theme.ink)
        case "checkbox":
            PartCheckbox(node: node, pluginID: pluginID)
        case "picker":
            PartPicker(node: node, pluginID: pluginID)
        case "segmented":
            PartSegmented(node: node, pluginID: pluginID)
        case "slider":
            PartSlider(node: node, pluginID: pluginID)
        case "stepper":
            PartStepper(node: node, pluginID: pluginID)
        case "date":
            PartDate(node: node, pluginID: pluginID)
        case "menu":
            PartMenu(node: node, pluginID: pluginID)
        default:
            EmptyView()
        }
    }

    private func color(_ name: String?) -> Color {
        switch name {
        case "secondary": return theme.ink2
        case "accent": return chrome.accent
        default: return PartColor.named(name) ?? theme.ink
        }
    }
}

// MARK: - What every part can have

/// Size and room: `width`, `height`, `minWidth`, `maxWidth`, `minHeight`, `grow`, `padding`, `opacity`.
struct NodeFrame: ViewModifier {
    let node: ViewNode

    private func points(_ key: String) -> CGFloat? { node.number(key).map { CGFloat(max(0, min($0, 4000))) } }

    func body(content: Content) -> some View {
        let sized = points("width") != nil || points("height") != nil
        let bounded = points("minWidth") != nil || points("maxWidth") != nil || points("minHeight") != nil || node.bool("grow") == true
        if !sized, !bounded, node.props["padding"] == nil, node.props["opacity"] == nil {
            content
        } else {
            content
                .frame(width: points("width"), height: points("height"))
                .frame(minWidth: points("minWidth"), maxWidth: node.bool("grow") == true ? .infinity : points("maxWidth"),
                       minHeight: points("minHeight"), alignment: .leading)
                .padding(points("padding") ?? 0)
                .opacity(node.number("opacity").map { min(max($0, 0), 1) } ?? 1)
        }
    }
}

/// A hint on hover (`help`), a right-click menu (`contextMenu`), and dragging one part onto another
/// (`drag` on what is dragged, `onDrop` on where it may land).
struct NodeExtras: ViewModifier {
    let node: ViewNode
    let pluginID: String

    func body(content: Content) -> some View {
        let items = PartMenuItem.list(node.array("contextMenu"))
        let dragged = node.props["drag"]
        let drop = node.string("onDrop")
        if items.isEmpty, node.props["help"] == nil, dragged == nil, drop == nil {
            content
        } else {
            content
                .help(node.string("help") ?? "")
                .contextMenu { if !items.isEmpty { PartMenuItems(items: items, pluginID: pluginID) } }
                .modifier(PartDragSource(data: dragged, pluginID: pluginID))
                .modifier(PartDropTarget(handler: drop, pluginID: pluginID))
        }
    }
}

// MARK: - Text

struct PartText: View {
    let node: ViewNode
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme

    var body: some View {
        let raw = node.string("text") ?? ""
        let align = node.string("align")
        text(raw)
            .font(font)
            .foregroundStyle(color)
            .strikethrough(node.bool("strike") ?? false)
            .multilineTextAlignment(align == "center" ? .center : align == "trailing" ? .trailing : .leading)
            .lineLimit(node.number("lines").map { max(1, Int($0)) })
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func text(_ raw: String) -> Text {
        if node.bool("markdown") == true,
           let rich = try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(rich)
        }
        return Text(raw)
    }

    private var font: Font {
        let weight: Font.Weight? = switch node.string("weight") {
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        default: nil
        }
        switch node.string("style") {
        case "large": return theme.font(11, weight: weight ?? .semibold, title: true)
        case "title": return theme.font(3, weight: weight ?? .semibold, title: true)
        case "headline": return theme.font(weight: weight ?? .semibold)
        case "caption": return theme.font(-2, weight: weight ?? .regular)
        case "mono": return .system(size: theme.size - 1, weight: weight ?? .regular, design: .monospaced)
        default: return theme.font(weight: weight ?? .regular)
        }
    }

    private var color: Color {
        switch node.string("color") {
        case "secondary": theme.ink2
        case "accent": chrome.accent
        case let name: PartColor.named(name) ?? theme.ink
        }
    }
}

// MARK: - Buttons

struct PartButton: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme

    var body: some View {
        let title = node.string("title") ?? ""
        let symbol = node.string("symbol")
        // "primary" and "prominent" are what other kits call the main button.
        let style = ["primary", "prominent"].contains(node.string("style") ?? "") ? "main" : node.string("style")
        Group {
            if title.isEmpty, let symbol {
                // An icon alone: a small square that lights up under the pointer.
                Button { tap() } label: { Image(systemName: symbol) }
                    .buttonStyle(IconButtonStyle(tint: style == "destructive" ? Color(nsColor: .systemRed) : theme.ink.opacity(0.8), size: 26, iconSize: 12))
            } else {
                Button { tap() } label: {
                    HStack(spacing: 5) {
                        if let symbol { Image(systemName: symbol) }
                        Text(title)
                    }
                    .foregroundStyle(style == "destructive" ? AnyShapeStyle(Color(nsColor: .systemRed)) : AnyShapeStyle(style == "main" ? chrome.buttonInk : theme.ink))
                }
                .buttonStyle(BarButtonStyle(main: style == "main"))
            }
        }
        .disabled(node.bool("disabled") ?? false)
    }

    private func tap() { PluginCall.run(pluginID, node.string("onTap")) }
}

// MARK: - Cards and folds

/// A soft raised box. With `onTap` it presses like a button.
struct PartCard: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let tappable = node.string("onTap") != nil
        VStack(alignment: .leading, spacing: CGFloat(node.number("spacing") ?? 8)) {
            if node.string("title") != nil || node.string("symbol") != nil {
                HStack(spacing: 7) {
                    if let symbol = node.string("symbol") { Image(systemName: Symbol.filled(symbol)).foregroundStyle(theme.ink2) }
                    VStack(alignment: .leading, spacing: 1) {
                        if let title = node.string("title") { Text(title).font(theme.font(weight: .semibold)).foregroundStyle(theme.ink) }
                        if let subtitle = node.string("subtitle") { Text(subtitle).font(theme.font(-2)).foregroundStyle(theme.ink2) }
                    }
                }
            }
            NodeChildren(nodes: node.children, pluginID: pluginID)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.ink.opacity(tappable && hovering ? 0.1 : 0.055), in: shape)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .onTapGesture { if tappable { PluginCall.run(pluginID, node.string("onTap")) } }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// A title that folds what is under it. It keeps its own open or shut unless the plugin sets `open`.
struct PartDisclosure: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @State private var own = true
    @State private var seeded = false

    var body: some View {
        let open = node.bool("open") ?? own
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(theme.spring) { own = !open }
                PluginCall.run(pluginID, node.string("onToggle"), [.bool(!open)])
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(theme.ink2)
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text(node.string("title") ?? "").font(theme.font(weight: .medium)).foregroundStyle(theme.ink)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: CGFloat(node.number("spacing") ?? 8)) { NodeChildren(nodes: node.children, pluginID: pluginID) }
                    .padding(.leading, 15)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .onAppear { if !seeded { seeded = true; own = node.bool("startOpen") ?? true } }
    }
}

// MARK: - Menus

struct PartMenuItem: Identifiable {
    var id: Int
    var title: String
    var symbol: String?
    var handler: String?
    var destructive = false
    var divider = false
    var disabled = false
    var ticked = false
    var children: [PartMenuItem] = []

    /// Reads `[{ title, symbol, onTap, destructive, disabled, ticked, items }, { divider: true }]`.
    static func list(_ values: [JSONValue]) -> [PartMenuItem] {
        values.prefix(40).enumerated().compactMap { index, value in
            if value["divider"]?.boolValue == true || value.stringValue == "-" { return PartMenuItem(id: index, title: "", divider: true) }
            guard let title = value["title"]?.displayText, !title.isEmpty else { return nil }
            return PartMenuItem(id: index, title: title, symbol: value["symbol"]?.stringValue, handler: value["onTap"]?.stringValue,
                                destructive: value["destructive"]?.boolValue ?? false, disabled: value["disabled"]?.boolValue ?? false,
                                ticked: value["ticked"]?.boolValue ?? false, children: list(value["items"]?.arrayValue ?? []))
        }
    }
}

struct PartMenuItems: View {
    let items: [PartMenuItem]
    let pluginID: String

    var body: some View {
        ForEach(items) { item in
            if item.divider {
                Divider()
            } else if !item.children.isEmpty {
                Menu(item.title) { PartMenuItems(items: item.children, pluginID: pluginID) }
            } else {
                Button(role: item.destructive ? .destructive : nil) { PluginCall.run(pluginID, item.handler) } label: {
                    if item.ticked { Label(item.title, systemImage: "checkmark") }
                    else if let symbol = item.symbol { Label(item.title, systemImage: symbol) } else { Text(item.title) }
                }
                .disabled(item.disabled)
            }
        }
    }
}

/// A button that opens a menu: `{ title, symbol, items }`.
struct PartMenu: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let title = node.string("title") ?? ""
        let symbol = node.string("symbol") ?? (title.isEmpty ? "ellipsis" : nil)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Menu {
            PartMenuItems(items: PartMenuItem.list(node.array("items")), pluginID: pluginID)
        } label: {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol) }
                if !title.isEmpty { Text(title) }
            }
            .font(theme.font(weight: .medium))
            .foregroundStyle(theme.ink)
            .padding(.horizontal, title.isEmpty ? 0 : 10)
            .frame(minWidth: 26, minHeight: 26)
            .background(theme.ink.opacity(hovering ? 0.16 : (title.isEmpty ? 0 : 0.1)), in: shape)
            .contentShape(shape)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
    }
}
