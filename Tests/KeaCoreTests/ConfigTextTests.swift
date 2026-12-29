import Foundation
import Testing
@testable import KeaCore

private let kea: JSONValue = ["command": "/Applications/Kea.app/Contents/Helpers/kea", "args": ["mcp"]]

@Suite("Other apps' settings files") struct ConfigTextTests {
    @Test func jsonKeepsEverythingElse() throws {
        let old = """
        // My settings
        {
          "theme": "One Dark", // the good one
          "big": 12345678901234567890,
          "context_servers": {
            "other": { "command": "npx", "env": { "KEY": "a\\/b\\u00e9" } } /* keep */
          },
          "last": [1, 2,],
        }

        """
        let new = try ConfigText.set("kea", to: kea, at: ["context_servers"], inJSON: old)
        #expect(new == """
        // My settings
        {
          "theme": "One Dark", // the good one
          "big": 12345678901234567890,
          "context_servers": {
            "other": { "command": "npx", "env": { "KEY": "a\\/b\\u00e9" } }, /* keep */
            "kea": {
              "command": "/Applications/Kea.app/Contents/Helpers/kea",
              "args": ["mcp"]
            }
          },
          "last": [1, 2,],
        }

        """)
        #expect(try ConfigText.set("kea", to: kea, at: ["context_servers"], inJSON: new) == new)
        #expect(try ConfigText.remove("kea", at: ["context_servers"], inJSON: new) == old)
        let moved = try ConfigText.set("kea", to: ["command": "/new", "args": ["mcp"]], at: ["context_servers"], inJSON: new)
        #expect(moved == new.replacingOccurrences(of: "/Applications/Kea.app/Contents/Helpers/kea", with: "/new"))
        #expect(try ConfigText.value(at: ["context_servers", "kea", "command"], inJSON: moved) == "/new")
    }

    @Test func jsonShapes() throws {
        let made = "{\n  \"mcpServers\": {\n    \"kea\": {\n      \"command\": \"/Applications/Kea.app/Contents/Helpers/kea\",\n      \"args\": [\"mcp\"]\n    }\n  }\n}"
        for empty in ["", "  \n", "{}\n", "{\n}\n"] {
            let new = try ConfigText.set("kea", to: kea, at: ["mcpServers"], inJSON: empty)
            #expect(new.trimmingCharacters(in: .newlines) == made)
        }
        // One line stays one line; tabs stay tabs; a trailing comma stays one.
        #expect(try ConfigText.set("kea", to: "x", at: ["m"], inJSON: #"{"m":{"a":1}}"#) == #"{"m":{"a":1, "kea": "x"}}"#)
        #expect(try ConfigText.set("kea", to: ["a": 1], at: ["m"], inJSON: "{\n\t\"m\": {\n\t\t\"b\": 1,\n\t},\n}") == "{\n\t\"m\": {\n\t\t\"b\": 1,\n\t\t\"kea\": {\n\t\t\t\"a\": 1\n\t\t},\n\t},\n}")
        #expect(try ConfigText.set("kea", to: 1, at: ["a.b", "c"], inJSON: "{\n  \"z\": 0\n}") == "{\n  \"z\": 0,\n  \"a.b\": {\n    \"c\": {\n      \"kea\": 1\n    }\n  }\n}")
        #expect(try ConfigText.remove("kea", at: ["m"], inJSON: #"{"m":{"kea": 1, "a":1}}"#) == #"{"m":{"a":1}}"#)
        #expect(try ConfigText.remove("kea", at: ["m"], inJSON: #"{"m":{"a":1, "kea": 2}}"#).filter { $0 != " " } == #"{"m":{"a":1}}"#)
        #expect(try ConfigText.remove("kea", at: ["none"], inJSON: "{}") == "{}")
    }

    @Test func jsonLeavesWhatItCannotRead() {
        for broken in ["{", "{\"a\" 1}", "{\"a\": 1 \"b\": 2}", "[1]", "{\"m\": 5}", "{\"m\": {}} x", "{\"a\": \"\\", "/* open", "{\"a\": tru}"] {
            #expect(throws: (any Error).self) { try ConfigText.set("kea", to: kea, at: ["m"], inJSON: broken) }
        }
        #expect(throws: (any Error).self) { try ConfigText.set("kea", to: kea, at: ["m"], inJSON: String(repeating: "[", count: 5000)) }
    }

    private let lines = [(key: "command", value: "\"/kea\""), (key: "args", value: "[\"mcp\"]")]

    @Test func toml() throws {
        let old = """
        model = "x"
        notes = \"\"\"
        [mcp_servers.kea]
        \"\"\"

        [mcp_servers.other] # mine
        command = "npx"
        args = [
          "a", # ]
          "b",
        ]

        # About projects
        [projects."/Users/me/[x]"]
        trust = "yes"

        """
        #expect(!ConfigText.hasTable("mcp_servers.kea", inTOML: old))
        let new = try ConfigText.set(lines, inTable: "mcp_servers.kea", ofTOML: old)
        #expect(new == old + "\n[mcp_servers.kea]\ncommand = \"/kea\"\nargs = [\"mcp\"]\n")
        #expect(try ConfigText.set(lines, inTable: "mcp_servers.kea", ofTOML: new) == new)
        #expect(try ConfigText.remove(table: "mcp_servers.kea", fromTOML: new) == old)
        #expect(ConfigText.value("command", inTable: "mcp_servers.kea", ofTOML: new) == "\"/kea\"")
        // What a person set for Kea themselves stays; a list over several lines is changed whole.
        let own = "[mcp_servers.kea]\nenabled = false\ncommand = \"/old\"\nargs = [\n  \"x\",\n]\n\n[mcp_servers.kea.tools.click]\nask = true\n\n# Next\n[z]\n"
        let changed = try ConfigText.set(lines, inTable: "mcp_servers.kea", ofTOML: own)
        #expect(changed == "[mcp_servers.kea]\nenabled = false\ncommand = \"/kea\"\nargs = [\"mcp\"]\n\n[mcp_servers.kea.tools.click]\nask = true\n\n# Next\n[z]\n")
        #expect(try ConfigText.remove(table: "mcp_servers.kea", fromTOML: changed) == "# Next\n[z]\n")
        #expect(try ConfigText.set(lines, inTable: "mcp_servers.kea", ofTOML: "") == "[mcp_servers.kea]\ncommand = \"/kea\"\nargs = [\"mcp\"]\n")
        for other in ["mcp_servers = {}\n", "mcp_servers.kea.command = \"x\"\n", "a = 1\r\n",
                      "[mcp_servers]\nkea = { command = \"x\" }\n", "[mcp_servers]\n\"kea\".command = \"x\"\n\n[z]\n"] {
            #expect(throws: (any Error).self) { try ConfigText.set(lines, inTable: "mcp_servers.kea", ofTOML: other) }
            #expect(throws: (any Error).self) { try ConfigText.remove(table: "mcp_servers.kea", fromTOML: other) }
        }
        // Brackets in the comment behind a header are not part of its name.
        let noted = "[mcp_servers.kea] # [old]\ncommand = \"/old\"\n"
        #expect(try ConfigText.set(lines, inTable: "mcp_servers.kea", ofTOML: noted) == "[mcp_servers.kea] # [old]\nargs = [\"mcp\"]\ncommand = \"/kea\"\n")
        #expect(try ConfigText.set(lines, inTable: "mcp_servers.kea", ofTOML: "[mcp_servers]\nother = { command = \"x\" }\n").hasSuffix("\n[mcp_servers.kea]\ncommand = \"/kea\"\nargs = [\"mcp\"]\n"))
    }
}
