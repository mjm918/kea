#if os(macOS)
import CoreServices
import Foundation

/// Puts Kea into the agents on this Mac: finds them, adds Kea to the settings file each one reads, and gives it the
/// guide. The app and the `kea` command both use it.
public struct AgentSetup: Sendable {
    public struct Agent: Identifiable, Sendable, Equatable {
        public let id: String
        public let name: String
        var apps: [String] = []
        var commands: [String] = []
        var files: [File]
        /// Where it looks for skills. Nil: it has no such place.
        var skills: String?
        /// What makes it see Kea after the setup.
        public var next = "Start a new chat in it."
        public static func == (a: Agent, b: Agent) -> Bool { a.id == b.id }
    }

    struct File: Sendable {
        enum Shape: Sendable {
            /// `"kea": {"command": "…", "args": ["mcp"]}`, with what an agent wants besides.
            case plain([String: JSONValue] = [:])
            /// `"kea": {"type": "local", "command": ["…", "mcp"]}`
            case list
            case toml
        }
        let path: String
        var keys = ["mcpServers"]
        var shape = Shape.plain()
        /// Only when this app is there.
        var app: String?
    }

    public enum State: Sendable, Equatable {
        case missing
        /// It is in there, but points to another copy of Kea, or has no guide yet.
        case old
        case ready
        /// The file can't be read, so Kea leaves it alone. In plain words.
        case unreadable(String)
    }

    public struct Found: Identifiable, Sendable, Equatable {
        public let agent: Agent
        public let app: URL?
        public var state: State
        public var id: String { agent.id }
    }

    private static let shared = ".agents/skills"
    private static let stdio: File.Shape = .plain(["type": "stdio"])

    static let all: [Agent] = [
        Agent(id: "claude-code", name: "Claude Code", commands: ["claude"], files: [File(path: ".claude.json", shape: stdio)], skills: ".claude/skills"),
        Agent(id: "claude", name: "Claude", apps: ["com.anthropic.claudefordesktop"],
              files: [File(path: "Library/Application Support/Claude/claude_desktop_config.json")], next: "Quit Claude and open it again."),
        Agent(id: "codex", name: "Codex", apps: ["com.openai.codex"], commands: ["codex"], files: [File(path: ".codex/config.toml", shape: .toml)], skills: shared,
              next: "Open Codex again."),
        Agent(id: "cursor", name: "Cursor", apps: ["com.todesktop.230313mzl4w4u92"], commands: ["cursor-agent"], files: [File(path: ".cursor/mcp.json", shape: stdio)],
              skills: shared, next: "Open Cursor again."),
        Agent(id: "vscode", name: "VS Code and Copilot", apps: ["com.microsoft.VSCode"], commands: ["copilot"],
              files: [File(path: "Library/Application Support/Code/User/mcp.json", keys: ["servers"], shape: stdio, app: "com.microsoft.VSCode"),
                      File(path: ".copilot/mcp-config.json", shape: .plain(["type": "stdio", "tools": ["*"]]))], skills: ".copilot/skills"),
        Agent(id: "gemini", name: "Gemini CLI", commands: ["gemini"], files: [File(path: ".gemini/settings.json")], skills: shared),
        Agent(id: "antigravity", name: "Antigravity", apps: ["com.google.antigravity", "com.google.antigravity-ide"], commands: ["agy"],
              files: [File(path: ".gemini/config/mcp_config.json")], skills: shared),
        Agent(id: "zed", name: "Zed", apps: ["dev.zed.Zed"], commands: ["zed"], files: [File(path: ".config/zed/settings.json", keys: ["context_servers"])], skills: shared),
        Agent(id: "opencode", name: "opencode", apps: ["ai.opencode.desktop"], commands: ["opencode"],
              files: [File(path: ".config/opencode/opencode.json", keys: ["mcp"], shape: .list)], skills: shared),
        Agent(id: "crush", name: "Crush", commands: ["crush"], files: [File(path: ".config/crush/crush.json", keys: ["mcp"], shape: stdio)], skills: shared),
        Agent(id: "devin", name: "Devin (Windsurf)", apps: ["com.exafunction.windsurf"], commands: ["devin"],
              files: [File(path: ".config/devin/mcp_config.json")], skills: shared, next: "Open it again."),
        Agent(id: "kiro", name: "Kiro", apps: ["dev.kiro.desktop"], commands: ["kiro-cli"], files: [File(path: ".kiro/settings/mcp.json")], skills: ".kiro/skills"),
        Agent(id: "amp", name: "Amp", apps: ["com.ampcode.amp.macos"], commands: ["amp"], files: [File(path: ".config/amp/settings.json", keys: ["amp.mcpServers"])], skills: shared),
        Agent(id: "droid", name: "Factory Droid", commands: ["droid"], files: [File(path: ".factory/mcp.json", shape: stdio)], skills: shared),
        Agent(id: "qwen", name: "Qwen Code", commands: ["qwen"], files: [File(path: ".qwen/settings.json")], skills: shared),
        Agent(id: "cline", name: "Cline", apps: ["bot.cline.app"], commands: ["cline"], files: [File(path: ".cline/data/settings/cline_mcp_settings.json")], skills: shared),
        Agent(id: "warp", name: "Warp", apps: ["dev.warp.Warp-Stable"], files: [File(path: ".warp/.mcp.json")], skills: shared),
        Agent(id: "lmstudio", name: "LM Studio", apps: ["ai.elementlabs.lmstudio"], files: [File(path: ".lmstudio/mcp.json")], next: "Open LM Studio again."),
    ]

    let home: URL
    /// Where programs are looked for: the real home, also when a test writes to another one.
    let programs: URL
    private let everywhere: Bool
    public let helper: String
    let appURL: @Sendable (String) -> URL?

    public init(helper: String, home: URL? = nil, programs: URL? = nil, appURL: (@Sendable (String) -> URL?)? = nil) {
        let real = FileManager.default.homeDirectoryForCurrentUser
        self.helper = helper
        self.home = home ?? real
        self.programs = programs ?? real
        everywhere = programs == nil
        self.appURL = appURL ?? Self.app
    }

    // MARK: What is there

    public func agent(_ id: String) -> Agent? { Self.all.first { $0.id == id } }

    /// The agents on this Mac. A settings folder alone does not count: those stay behind when an app is deleted.
    public func found() -> [Found] {
        Self.all.compactMap { agent in
            let app = agent.apps.lazy.compactMap(appURL).first
            guard app != nil || agent.commands.contains(where: { program($0) != nil }) else { return nil }
            return Found(agent: agent, app: app, state: state(of: agent))
        }
    }

    public func state(of agent: Agent) -> State {
        var states: [State] = []
        for file in files(of: agent) {
            do {
                let text = try read(file), place = place(file, text)
                switch file.shape {
                case .toml:
                    guard ConfigText.hasTable("mcp_servers.kea", inTOML: text) else { states.append(.missing); continue }
                    states.append(ConfigText.value("command", inTable: "mcp_servers.kea", ofTOML: text) == JSONValue.string(helper).serialized() ? .ready : .old)
                default:
                    guard let now = try ConfigText.value(at: place + ["kea"], inJSON: text) else { states.append(.missing); continue }
                    states.append((now["command"]?.stringValue ?? now["command"]?[0]?.stringValue) == helper ? .ready : .old)
                }
            } catch { return .unreadable(Self.words(error)) }
        }
        if !states.contains(where: { $0 != .missing }) { return .missing }
        return states.contains { $0 != .ready } || guideIsOld(agent) ? .old : .ready
    }

    private func files(of agent: Agent) -> [File] { agent.files.filter { $0.app.map { appURL($0) != nil } ?? true } }

    /// Some agents read `x.jsonc` as well as `x.json`: the one that is there is the one to change.
    private func url(_ file: File) -> URL {
        let url = home.appendingPathComponent(file.path)
        if file.path.hasSuffix(".json"), !FileManager.default.fileExists(atPath: url.path) {
            let other = home.appendingPathComponent(file.path + "c")
            if FileManager.default.fileExists(atPath: other.path) { return other }
        }
        return url
    }

    private func read(_ file: File) throws -> String {
        let url = url(file)
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else { throw ConfigText.Problem("The file is not plain text.") }
        return text
    }

    /// Newer versions of opencode keep the servers one level deeper. The older place still works for them.
    private func place(_ file: File, _ text: String) -> [String] {
        if case .list = file.shape, let servers = try? ConfigText.value(at: file.keys + ["servers"], inJSON: text), servers.objectValue != nil, servers["command"] == nil {
            return file.keys + ["servers"]
        }
        return file.keys
    }

    func program(_ name: String) -> String? {
        var folders = [".local/bin", ".claude/local", ".bun/bin", ".opencode/bin", ".cargo/bin", ".deno/bin", ".volta/bin", ".npm-global/bin", ".asdf/shims",
                       ".local/share/mise/shims", "Library/pnpm", "go/bin", "bin"].map { programs.appendingPathComponent($0).path }
        if everywhere { folders += ["/opt/homebrew/bin", "/usr/local/bin"] }
        let nvm = programs.appendingPathComponent(".nvm/versions/node").path
        folders += ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin" }
        return folders.lazy.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @Sendable private static func app(_ id: String) -> URL? {
        let all = LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL] ?? []
        return all.first { !$0.path.contains("/.Trash/") && !$0.path.hasPrefix("/Volumes/") && FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: Putting Kea in, and taking it out

    public func connect(_ agent: Agent) throws {
        // Opened from a disk image or straight from Downloads, Kea is gone from there tomorrow.
        guard !helper.hasPrefix("/Volumes/"), !helper.contains("/AppTranslocation/") else { throw ConfigText.Problem("Move Kea to the Applications folder first.") }
        for file in files(of: agent) {
            if agent.id == "claude-code" { try askClaude(add: true, file); continue }
            try change(file) { text in
                switch file.shape {
                case .toml:
                    return try ConfigText.set([("command", JSONValue.string(helper).serialized()), ("args", "[\"mcp\"]")], inTable: "mcp_servers.kea", ofTOML: text)
                case .plain, .list:
                    let place = place(file, text)
                    // What the person set there themselves stays.
                    var entry = try ConfigText.value(at: place + ["kea"], inJSON: text)?.objectValue ?? [:]
                    for (key, value) in self.entry(file.shape) { entry[key] = value }
                    return try ConfigText.set("kea", to: .object(entry), at: place, inJSON: text)
                }
            }
        }
        try writeGuide(agent)
    }

    public func disconnect(_ agent: Agent) throws {
        for file in files(of: agent) {
            if agent.id == "claude-code" { try askClaude(add: false, file); continue }
            try change(file) { text in
                if case .toml = file.shape { return try ConfigText.remove(table: "mcp_servers.kea", fromTOML: text) }
                return try ConfigText.remove("kea", at: place(file, text), inJSON: text)
            }
        }
        // Others may read the guide from the same place.
        guard let skills = agent.skills, let guide = guide(agent), isOurs(guide),
              !Self.all.contains(where: { $0 != agent && $0.skills == skills && [.ready, .old].contains(state(of: $0)) }) else { return }
        try FileManager.default.removeItem(at: guide)
        let folder = guide.deletingLastPathComponent()
        if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? FileManager.default.removeItem(at: folder) }
    }

    /// For any other agent: what most of them take.
    public var entryForOthers: String {
        (try? ConfigText.set("kea", to: .object(entry(.plain())), at: ["mcpServers"], inJSON: "")) ?? ""
    }

    private func entry(_ shape: File.Shape) -> [String: JSONValue] {
        switch shape {
        case .plain(let more): ["command": .string(helper), "args": ["mcp"]].merging(more) { $1 }
        case .list: ["type": "local", "command": [.string(helper), "mcp"]]
        case .toml: [:]
        }
    }

    private func change(_ file: File, _ edit: (String) throws -> String) throws {
        // Through a link to the file itself: people keep these files elsewhere and link to them.
        let url = url(file).resolvingSymlinksInPath(), files = FileManager.default
        for _ in 0..<3 {
            let old = try read(file), new = try edit(old)
            if new == old { return }
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let rights = try? files.attributesOfItem(atPath: url.path)[.posixPermissions]
            // Its own app wrote to it in the meantime: look again.
            guard try read(file) == old else { continue }
            try Data(new.utf8).write(to: url, options: .atomic)
            // These files can hold keys: a new one is for this person only.
            try? files.setAttributes([.posixPermissions: rights ?? 0o600], ofItemAtPath: url.path)
            return
        }
        throw ConfigText.Problem("The file keeps changing. Close the app and try again.")
    }

    /// Claude Code keeps much more in its file and writes to it all the time, so it changes the file itself.
    private func askClaude(add: Bool, _ file: File) throws {
        func now() throws -> String? { try ConfigText.value(at: ["mcpServers", "kea", "command"], inJSON: read(file))?.stringValue }
        let old = try now()
        if add ? old == helper : old == nil { return }
        guard let claude = program("claude") else { throw ConfigText.Problem("Claude Code was not found.") }
        var said = ""
        if old != nil { said = QuietRun.run(claude, ["mcp", "remove", "--scope", "user", "kea"], home: home) }
        if add { said = QuietRun.run(claude, ["mcp", "add", "--scope", "user", "kea", "--", helper, "mcp"], home: home) }
        guard try now() == (add ? helper : nil) else {
            let line = said.split(separator: "\n").last.map(String.init) ?? "It gave no answer."
            throw ConfigText.Problem("Claude Code did not take it. \(line.prefix(160))")
        }
    }

    // MARK: The guide

    private func guide(_ agent: Agent) -> URL? {
        agent.skills.map { home.appendingPathComponent($0).appendingPathComponent(AgentGuide.skillName).appendingPathComponent("SKILL.md") }
    }

    private func isOurs(_ guide: URL) -> Bool { (try? String(contentsOf: guide, encoding: .utf8))?.contains(AgentGuide.mark) == true }

    private func guideIsOld(_ agent: Agent) -> Bool {
        guard let guide = guide(agent) else { return false }
        guard let text = try? String(contentsOf: guide, encoding: .utf8) else { return true }
        return text.contains(AgentGuide.mark) && text != AgentGuide.skill(helper: helper)
    }

    private func writeGuide(_ agent: Agent) throws {
        guard let guide = guide(agent), guideIsOld(agent) else { return }
        try FileManager.default.createDirectory(at: guide.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(AgentGuide.skill(helper: helper).utf8).write(to: guide, options: .atomic)
    }

    /// After an update of Kea: guides it wrote before are brought up to date. Nothing else is touched.
    public func refreshGuides() {
        for agent in Self.all { if let guide = guide(agent), isOurs(guide) { try? writeGuide(agent) } }
    }

    public static func words(_ error: any Error) -> String { (error as? ConfigText.Problem)?.message ?? error.localizedDescription }
}

/// Runs another program with no terminal and nothing to read, and with an end to the waiting. A program that touches
/// the terminal from behind another one is stopped by macOS, and whoever waits for it waits for good.
enum QuietRun {
    static func run(_ program: String, _ arguments: [String], home: URL, seconds: Double = 25) -> String {
        var pipe: [Int32] = [0, 0]
        guard Darwin.pipe(&pipe) == 0 else { return "" }
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes); close(pipe[0]) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, pipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, pipe[1], 2)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["TERM"] = "dumb"
        // A script finds its own interpreter next to it. An app started from the Dock has almost no PATH.
        environment["PATH"] = [URL(fileURLWithPath: program).deletingLastPathComponent().path, environment["PATH"] ?? "", "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"].joined(separator: ":")
        let words = ([program] + arguments).map { strdup($0) } + [nil], settings = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for text in words + settings { free(text) } }
        var id: pid_t = 0
        let started = posix_spawn(&id, program, &actions, &attributes, words, settings)
        close(pipe[1])
        guard started == 0 else { return "It could not be started." }

        var output = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        let end = Date().addingTimeInterval(seconds)
        var status: Int32 = 0, late = false
        while true {
            var wait = pollfd(fd: pipe[0], events: Int16(POLLIN), revents: 0)
            let left = end.timeIntervalSinceNow
            if left <= 0 { late = true; break }
            // It may leave a helper behind that keeps the pipe open: its own end is what counts.
            if poll(&wait, 1, Int32(min(left, 0.2) * 1000)) > 0 {
                let count = Darwin.read(pipe[0], &buffer, buffer.count)
                if count > 0 { output.append(buffer, count: count); continue }
                if count == 0 { break }
            } else if waitpid(id, &status, WNOHANG) == id { id = 0; break }
        }
        if id != 0 {
            // Out of the pipe does not mean over.
            while !late, waitpid(id, &status, WNOHANG) == 0 { if end.timeIntervalSinceNow <= 0 { late = true } else { usleep(20_000) } }
            if late { kill(-id, SIGKILL); waitpid(id, &status, 0); return "It did not finish in \(Int(seconds)) seconds." }
        }
        return String(decoding: output, as: UTF8.self)
    }
}
#endif
