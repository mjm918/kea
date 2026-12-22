import Foundation
import Observation

/// The places a plugin can plug into. The base app only draws these places;
/// everything you see inside them comes from a plugin.
public enum Slot: String, CaseIterable, Sendable {
    case toolbarItem      // a button or text in the toolbar
    case topBar           // a strip under the toolbar (the tab strip lives here)
    case sidebarSection   // a section inside the Desk sidebar
    case sidePanel        // a floating panel on the left or right edge
    case bottomPanel      // a panel under the page, like Dev View
    case pageLayer        // a layer over the page
    case command          // an entry in ⌘K
    case contextMenuItem  // an entry in the right-click menu
    case startPage        // the page a new tab shows
    case page             // a whole page of its own, shown in a tab
    case sheet            // a sheet over the window, for a form or a question
    case pageScript       // a script or style added to pages
    case assistantSkill   // extra know-how for the Assistant
    case agentTool        // a tool for the Assistant and outside agents
    case shortcut         // a keyboard shortcut
    case look             // a look

    public var plainName: String {
        switch self {
        case .toolbarItem: return "Toolbar item"
        case .topBar: return "Top bar"
        case .sidebarSection: return "Sidebar section"
        case .sidePanel: return "Side panel"
        case .bottomPanel: return "Panel under the page"
        case .pageLayer: return "Layer over the page"
        case .command: return "Command in ⌘K"
        case .contextMenuItem: return "Right-click item"
        case .startPage: return "Start page"
        case .page: return "Page of its own"
        case .sheet: return "Sheet over the window"
        case .pageScript: return "Page script"
        case .assistantSkill: return "Assistant skill"
        case .agentTool: return "Tool for agents"
        case .shortcut: return "Shortcut"
        case .look: return "Look"
        }
    }
}

/// A native part description. Plugins written in JavaScript describe their UI with these,
/// and the app draws real native controls from them.
public struct ViewNode: Equatable, Sendable {
    public var type: String
    public var props: [String: JSONValue]
    public var children: [ViewNode]

    public init(type: String, props: [String: JSONValue] = [:], children: [ViewNode] = []) {
        self.type = type; self.props = props; self.children = children
    }

    /// The part kinds the app knows how to draw.
    public static let knownTypes: Set<String> = [
        "vstack", "hstack", "text", "label", "button", "list", "row", "divider", "spacer",
        "symbol", "field", "toggle", "progress", "section",
        // Layout
        "scroll", "grid", "card", "header", "disclosure",
        // Things to show
        "image", "tag", "stat", "empty", "chart", "table",
        // Things to change
        "textarea", "checkbox", "picker", "segmented", "slider", "stepper", "date", "menu",
        // A talk with an agent of the plugin's own
        "chat",
        // Things to drag
        "board", "sortable",
    ]

    public init?(json: JSONValue) {
        // Plain words stand for a text part, so a list of children can mix the two.
        if let text = json.stringValue {
            type = "text"; props = ["text": .string(text)]; children = []
            return
        }
        guard let o = json.objectValue, let type = o["type"]?.stringValue, ViewNode.knownTypes.contains(type) else { return nil }
        self.type = type
        var props = o
        props["type"] = nil
        props["children"] = nil
        self.props = props
        self.children = (o["children"]?.arrayValue ?? []).compactMap(ViewNode.init(json:))
    }

    public func string(_ key: String) -> String? { props[key]?.stringValue }
    public func bool(_ key: String) -> Bool? { props[key]?.boolValue }
    public func number(_ key: String) -> Double? { props[key]?.doubleValue }
    public func array(_ key: String) -> [JSONValue] { props[key]?.arrayValue ?? [] }
    /// A part kept in a property, like the custom face of a board card.
    public func node(_ key: String) -> ViewNode? { props[key].flatMap(ViewNode.init(json:)) }

    /// The name a part keeps from one drawing to the next: its own `id`, or else its place in the list.
    /// With names, a row that moves keeps what was typed in it and slides to its new place.
    public static func keys(for nodes: [ViewNode]) -> [String] {
        var seen = Set<String>()
        return nodes.enumerated().map { index, node in
            if let id = node.string("id"), !id.isEmpty, seen.insert("id:" + id).inserted { return "id:" + id }
            return "#\(index)"
        }
    }

    /// The part and everything inside it holds a part of this kind.
    public func holds(_ kind: String) -> Bool { type == kind || children.contains { $0.holds(kind) } }
}

/// What fills a panel or bar: a part that ships in the app, or a tree a script plugin described.
public enum ViewContent: Equatable, Sendable {
    case native(String)
    case tree(ViewNode)
}

public struct ToolbarItemSpec: Sendable {
    public var title: String?
    public var symbol: String?
    public var help: String?
    /// "leading", "center" or "trailing".
    public var placement: String
    /// A native part to draw instead of the plain title and symbol.
    public var native: String?
    public var action: (@MainActor @Sendable () -> Void)?

    public init(title: String? = nil, symbol: String? = nil, help: String? = nil, placement: String = "trailing",
                native: String? = nil, action: (@MainActor @Sendable () -> Void)? = nil) {
        self.title = title; self.symbol = symbol; self.help = help; self.placement = placement
        self.native = native; self.action = action
    }
}

public struct PanelSpec: Sendable {
    public var title: String
    public var symbol: String?
    /// For side panels: "leading" or "trailing". The look can flip the sides.
    public var edge: String
    public var content: ViewContent
    /// Width for side panels and sheets, height for bars.
    public var size: Double?
    /// For sheets: what the plugin wants called when the user closes it.
    public var onClose: String?

    public init(title: String, symbol: String? = nil, edge: String = "leading", content: ViewContent, size: Double? = nil,
                onClose: String? = nil) {
        self.title = title; self.symbol = symbol; self.edge = edge; self.content = content; self.size = size
        self.onClose = onClose
    }
}

public struct CommandSpec: Sendable {
    public var title: String
    public var subtitle: String?
    public var symbol: String?
    /// A shortcut like "cmd+k" or "ctrl+cmd+s". Shown next to the command.
    public var shortcut: String?
    public var run: @MainActor @Sendable () -> Void

    public init(title: String, subtitle: String? = nil, symbol: String? = nil, shortcut: String? = nil,
                run: @escaping @MainActor @Sendable () -> Void) {
        self.title = title; self.subtitle = subtitle; self.symbol = symbol; self.shortcut = shortcut; self.run = run
    }
}

public struct PageScriptSpec: Equatable, Sendable {
    /// Site names this runs on, like "example.com". Empty means every site.
    public var sites: [String]
    public var js: String
    public var css: String

    public init(sites: [String] = [], js: String = "", css: String = "") { self.sites = sites; self.js = js; self.css = css }

    public func applies(toHost host: String) -> Bool {
        if sites.isEmpty { return true }
        let h = host.lowercased()
        return sites.contains { site in
            let s = site.lowercased()
            return h == s || h.hasSuffix("." + s)
        }
    }
}

public struct SkillSpec: Equatable, Sendable {
    public var name: String
    public var prompt: String
    public init(name: String, prompt: String) { self.name = name; self.prompt = prompt }
}

public enum Payload: Sendable {
    case toolbarItem(ToolbarItemSpec)
    case panel(PanelSpec)
    case command(CommandSpec)
    case pageScript(PageScriptSpec)
    case skill(SkillSpec)
    case tool(ToolSpec)
    case look(Look)
}

public struct Contribution: Identifiable, Sendable {
    /// "<plugin id>/<name>".
    public let id: String
    public let pluginID: String
    public let slot: Slot
    public var order: Int
    public var payload: Payload
}

/// Everything plugins have added, by slot. The app draws from this and nothing else.
@MainActor @Observable
public final class ContributionRegistry {
    public private(set) var items: [Contribution] = []
    /// Called after any change. The MCP server uses it to tell agents that the tool list changed.
    @ObservationIgnored public var onChange: ((Slot) -> Void)?

    public init() {}

    public func all(_ slot: Slot) -> [Contribution] {
        items.filter { $0.slot == slot }.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
    }

    public func item(_ id: String) -> Contribution? { items.first { $0.id == id } }

    func add(_ c: Contribution) {
        items.removeAll { $0.id == c.id }
        items.append(c)
        onChange?(c.slot)
    }

    func update(_ id: String, _ change: (inout Contribution) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        onChange?(items[i].slot)
    }

    func remove(_ id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let slot = items[i].slot
        items.remove(at: i)
        onChange?(slot)
    }

    // Typed reads, so the app does not have to switch on payloads everywhere.

    public func toolbarItems() -> [(Contribution, ToolbarItemSpec)] {
        all(.toolbarItem).compactMap { c in if case .toolbarItem(let s) = c.payload { return (c, s) }; return nil }
    }

    public func panels(_ slot: Slot) -> [(Contribution, PanelSpec)] {
        all(slot).compactMap { c in if case .panel(let s) = c.payload { return (c, s) }; return nil }
    }

    public func commands(_ slot: Slot = .command) -> [(Contribution, CommandSpec)] {
        all(slot).compactMap { c in if case .command(let s) = c.payload { return (c, s) }; return nil }
    }

    public func pageScripts() -> [(Contribution, PageScriptSpec)] {
        all(.pageScript).compactMap { c in if case .pageScript(let s) = c.payload { return (c, s) }; return nil }
    }

    public func skills() -> [SkillSpec] {
        all(.assistantSkill).compactMap { c in if case .skill(let s) = c.payload { return s }; return nil }
    }

    public func tools() -> [ToolSpec] {
        all(.agentTool).compactMap { c in if case .tool(let s) = c.payload { return s }; return nil }
    }

    public func looks() -> [(Contribution, Look)] {
        all(.look).compactMap { c in if case .look(let s) = c.payload { return (c, s) }; return nil }
    }
}
