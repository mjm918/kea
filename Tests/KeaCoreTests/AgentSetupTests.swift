import Foundation
import Testing
@testable import KeaCore

@Suite("Setting up agents") struct AgentSetupTests {
    private let kea = "/Applications/Kea.app/Contents/Helpers/kea"

    /// A home of its own, with these programs in it and no apps but these.
    private func home(_ commands: [String] = [], apps: Set<String> = []) throws -> (URL, AgentSetup) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("kea-agents-\(UUID().uuidString)")
        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in commands { FileManager.default.createFile(atPath: bin.appendingPathComponent(name).path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755]) }
        return (home, AgentSetup(helper: kea, home: home, programs: home, appURL: { apps.contains($0) ? URL(fileURLWithPath: "/Applications/X.app") : nil }))
    }

    @Test func everyAgentGoesInAndComesOut() throws {
        let (home, setup) = try home(apps: ["com.microsoft.VSCode"])
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(Set(AgentSetup.all.map(\.id)).count == AgentSetup.all.count)
        for agent in AgentSetup.all where agent.id != "claude-code" {
            #expect(setup.state(of: agent) == .missing)
            try setup.connect(agent)
            #expect(setup.state(of: agent) == .ready, "\(agent.name)")
            // A second time changes nothing.
            try setup.connect(agent)
            #expect(setup.state(of: agent) == .ready)
        }
        let guide = home.appendingPathComponent(".agents/skills/\(AgentGuide.skillName)/SKILL.md")
        #expect(try String(contentsOf: guide, encoding: .utf8) == AgentGuide.skill(helper: kea))
        let rights = try FileManager.default.attributesOfItem(atPath: home.appendingPathComponent(".cursor/mcp.json").path)[.posixPermissions] as? Int
        #expect(rights == 0o600)
        for agent in AgentSetup.all where agent.id != "claude-code" {
            #expect(FileManager.default.fileExists(atPath: guide.path) == true || agent.skills != ".agents/skills")
            try setup.disconnect(agent)
            #expect(setup.state(of: agent) == .missing, "\(agent.name)")
        }
        // The last one that used it takes the guide along.
        #expect(!FileManager.default.fileExists(atPath: guide.deletingLastPathComponent().path))
    }

    @Test func whatIsThereStays() throws {
        let (home, setup) = try home(["cursor-agent", "opencode"])
        defer { try? FileManager.default.removeItem(at: home) }
        func put(_ path: String, _ text: String) throws {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        func text(_ path: String) throws -> String { try String(contentsOf: home.appendingPathComponent(path), encoding: .utf8) }
        #expect(setup.found().map(\.id) == ["cursor", "opencode"])
        // The jsonc file is the one in use, and a newer opencode has its servers one level down.
        let old = "{\n  // mine\n  \"mcp\": {\n    \"servers\": {}\n  }\n}\n"
        try put(".config/opencode/opencode.jsonc", old)
        let opencode = try #require(setup.agent("opencode"))
        try setup.connect(opencode)
        #expect(try ConfigText.value(at: ["mcp", "servers", "kea", "command"], inJSON: text(".config/opencode/opencode.jsonc")) == [.string(kea), "mcp"])
        #expect(try text(".config/opencode/opencode.jsonc").contains("// mine"))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/opencode/opencode.json").path))
        // Points to another copy of Kea: only that changes. The file is a link, and stays one.
        try put("dotfiles/mcp.json", #"{"mcpServers": {"kea": {"command": "/old/kea", "args": ["mcp"], "env": {"A": "b"}}}}"#)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".cursor"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".cursor/mcp.json"), withDestinationURL: home.appendingPathComponent("dotfiles/mcp.json"))
        let cursor = try #require(setup.agent("cursor"))
        #expect(setup.state(of: cursor) == .old)
        try setup.connect(cursor)
        #expect(try ConfigText.value(at: ["mcpServers", "kea"], inJSON: text("dotfiles/mcp.json")) == ["type": "stdio", "command": .string(kea), "args": ["mcp"], "env": ["A": "b"]])
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: home.appendingPathComponent(".cursor/mcp.json").path)) != nil)
        // A broken file is left alone, and said.
        try put("dotfiles/mcp.json", "{\n oops")
        #expect(setup.state(of: cursor) == .unreadable("Line 2 of the file can’t be read."))
        #expect(throws: (any Error).self) { try setup.connect(cursor) }
        #expect(try text("dotfiles/mcp.json") == "{\n oops")
        // A guide a person wrote under the same name is theirs.
        try put(".agents/skills/\(AgentGuide.skillName)/SKILL.md", "my own")
        try setup.connect(opencode)
        setup.refreshGuides()
        #expect(try text(".agents/skills/\(AgentGuide.skillName)/SKILL.md") == "my own")
    }

    @Test func aProgramThatNeverEndsIsNotWaitedForForGood() {
        let start = Date(), home = FileManager.default.temporaryDirectory
        #expect(QuietRun.run("/bin/sleep", ["30"], home: home, seconds: 0.5).contains("did not finish"))
        #expect(Date().timeIntervalSince(start) < 5)
        // No terminal to touch, and nothing to read.
        #expect(QuietRun.run("/bin/sh", ["-c", "read x; (: </dev/tty) 2>/dev/null && echo tty; echo $HOME; echo end >&2"], home: home) == "\(home.path)\nend\n")
    }

    @Test func movedOrMountedKeaIsRefused() throws {
        for helper in ["/Volumes/Kea/Kea.app/Contents/Helpers/kea", "/private/var/folders/x/AppTranslocation/1/d/Kea.app/Contents/Helpers/kea"] {
            let setup = AgentSetup(helper: helper, home: FileManager.default.temporaryDirectory.appendingPathComponent("none"))
            #expect(throws: (any Error).self) { try setup.connect(#require(setup.agent("cursor"))) }
        }
    }

    @Test func theGuideIsShortEnough() {
        // Claude Code cuts what a server says at 4,096 characters, Codex shows the first 512.
        #expect(AgentGuide.instructions.count < 2_000)
        #expect(AgentGuide.instructions.prefix(512).contains("console errors"))
        #expect(AgentGuide.skill(helper: "/A b/kea").contains("\"/A b/kea\" tools"))
        #expect(AgentGuide.skill(helper: kea).hasPrefix("---\nname: use-kea-browser\ndescription: "))
    }
}
