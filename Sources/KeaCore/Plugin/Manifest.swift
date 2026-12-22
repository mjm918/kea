import Foundation

/// The settings file of a plugin (`plugin.json`). It says what the plugin is and what it may touch.
public struct PluginManifest: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    /// One short line for the plugins list.
    public var summary: String
    /// An SF Symbols name for the plugin's own icon, in the plugin rail. Optional.
    public var symbol: String?
    /// "feature" or "look".
    public var kind: String
    /// The script file, for plugins written in JavaScript.
    public var main: String?
    /// The name of a part that ships inside the app, for built-in plugins.
    public var native: String?
    public var permissions: [String]
    /// Sites the plugin may send data to. Shown to the user as "Sends".
    public var hosts: [String]
    /// For look plugins: the look itself.
    public var look: Look?
    /// Whether it is on when first installed.
    public var enabled: Bool

    public init(id: String, name: String, version: String = "1.0.0", summary: String = "", symbol: String? = nil, kind: String = "feature",
                main: String? = nil, native: String? = nil, permissions: [String] = [], hosts: [String] = [],
                look: Look? = nil, enabled: Bool = true) {
        self.id = id; self.name = name; self.version = version; self.summary = summary; self.symbol = symbol; self.kind = kind
        self.main = main; self.native = native; self.permissions = permissions; self.hosts = hosts
        self.look = look; self.enabled = enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "feature"
        main = try c.decodeIfPresent(String.self, forKey: .main)
        native = try c.decodeIfPresent(String.self, forKey: .native)
        permissions = try c.decodeIfPresent([String].self, forKey: .permissions) ?? []
        hosts = try c.decodeIfPresent([String].self, forKey: .hosts) ?? []
        look = try c.decodeIfPresent(Look.self, forKey: .look)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

/// What a plugin may ask for. Anything not listed here cannot be asked for at all.
public enum PluginPermission: String, CaseIterable, Sendable {
    /// Read the address and title of the open page.
    case pageInfo = "page.info"
    /// Read the visible text of the open page. Never passwords or card fields.
    case pageText = "page.text"
    /// Run its own script or style inside pages. Needs the user's own yes before it runs.
    case pageScript = "page.script"
    /// With page.script: also see what is typed in password and card fields. Needs the user's own yes.
    case pageSecrets = "page.secrets"
    /// See the list of tabs and open new ones.
    case tabs = "tabs"
    /// Send data to the sites listed in `hosts`.
    case network = "network"
    /// Keep its own small notes on this device.
    case storage = "storage"
    /// Offer a tool to the Assistant and to outside agents.
    case agentTool = "agent.tool"
    /// Show notifications on this Mac.
    case notifications = "notifications"
    /// Ask the model Kea's Assistant uses, with the user's own settings. The plugin never holds the key.
    case ai = "ai"
    /// See the other plugins the user added, read and change what they keep, run their commands and tools.
    case plugins = "plugins"

    /// Plain words for the "Can read" and "Sends" lines.
    public var plainWords: String {
        switch self {
        case .pageInfo: return "The address and title of the open page"
        case .pageText: return "The text of the open page"
        case .pageScript: return "Its own code inside pages you open. It can see and change what is on them, and what you type there"
        case .pageSecrets: return "What you type in password and card fields"
        case .tabs: return "Your list of tabs"
        case .network: return "The internet, only the sites it lists"
        case .storage: return "Its own notes on this Mac"
        case .agentTool: return "Nothing by itself. It gives agents a new tool."
        case .notifications: return "Notifications on your Mac"
        case .ai: return "The model the Assistant uses, which can cost money on your Claude key (the plugin never sees the key)"
        case .plugins: return "The other plugins you added: what they keep, their commands and their tools"
        }
    }
}

public enum ManifestCheck {
    /// Things no plugin can ever be given. Kept as data so the list can be shown to the user.
    public static let neverAllowed = [
        "Run inside pages without your yes",
        "Read your passkeys or the passwords saved on your Mac",
        "Approve a risky step for you",
        "Give itself or another plugin more rights",
    ]

    public static func problems(in m: PluginManifest) -> [String] {
        var out: [String] = []
        let idOK = m.id.range(of: #"^[a-z0-9]+([.-][a-z0-9]+)+$"#, options: .regularExpression) != nil
        if !idOK { out.append("id must look like \"maker.plugin-name\" (small letters, numbers, dots, dashes)") }
        if m.name.trimmingCharacters(in: .whitespaces).isEmpty { out.append("name is empty") }
        if m.name.count > 40 { out.append("name is longer than 40 letters") }
        if let symbol = m.symbol, symbol.range(of: #"^[a-z0-9.]{1,60}$"#, options: .regularExpression) == nil {
            out.append("symbol must be an SF Symbols name like \"checklist\"")
        }
        if !["feature", "look"].contains(m.kind) { out.append("kind must be feature or look") }
        for p in m.permissions where PluginPermission(rawValue: p) == nil {
            out.append("\"\(p)\" is not something a plugin can ask for")
        }
        if m.kind == "look" {
            if let look = m.look { out += LookCheck.shapeProblems(in: look) } else { out.append("a look plugin needs a look") }
            if m.main != nil || !m.permissions.isEmpty { out.append("a look is data only: no script and no permissions") }
        } else if m.main == nil && m.native == nil {
            out.append("a feature plugin needs a main script")
        }
        if let main = m.main, main.contains("/") || main.contains("..") || !main.hasSuffix(".js") {
            out.append("main must be a .js file inside the plugin folder")
        }
        if m.permissions.contains(PluginPermission.pageSecrets.rawValue), !m.permissions.contains(PluginPermission.pageScript.rawValue) {
            out.append("page.secrets only works together with page.script")
        }
        if !m.hosts.isEmpty && !m.permissions.contains(PluginPermission.network.rawValue) {
            out.append("hosts are listed but the network permission is not")
        }
        for h in m.hosts where h.contains("/") || h.contains("*") || h.isEmpty {
            out.append("host \"\(h)\" must be a plain site name like api.example.com")
        }
        return out
    }
}
