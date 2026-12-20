import Foundation
import Testing
@testable import KeaCore

@Suite struct DevTests {
    @Test func explainsCommonErrors() {
        #expect(DevExplain.plainWords("TypeError: undefined is not an object (evaluating 'cart.items.map')")?.hasPrefix("“cart.items” is empty (undefined), so the code can't read “map”") == true)
        #expect(DevExplain.plainWords("TypeError: cart.items is undefined")?.hasPrefix("“cart.items” is empty") == true)
        #expect(DevExplain.plainWords("TypeError: Cannot read properties of undefined (reading 'map')")?.contains("“map”") == true)
        #expect(DevExplain.plainWords("ReferenceError: Can't find variable: gtag")?.contains("“gtag”") == true)
        #expect(DevExplain.plainWords("ReferenceError: jQuery is not defined")?.contains("“jQuery”") == true)
        #expect(DevExplain.plainWords("TypeError: api.load is not a function")?.contains("“api.load”") == true)
        #expect(DevExplain.plainWords("Origin http://localhost:5173 is not allowed by Access-Control-Allow-Origin.")?.contains("CORS") == true)
        #expect(DevExplain.plainWords("Failed to load resource: the server responded with a status of 404 (Not Found)")?.contains("404") == true)
        #expect(DevExplain.plainWords("SyntaxError: JSON Parse error: Unrecognized token '<'")?.contains("JSON") == true)
        #expect(DevExplain.plainWords("Unhandled promise: TypeError: Load failed")?.contains("Nothing caught") == true)
        #expect(DevExplain.plainWords("Hello from the app") == nil)
        #expect(DevExplain.plainWords(status: 500, error: nil)?.contains("server's own log") == true)
        #expect(DevExplain.plainWords(status: 200, error: nil) == nil)
    }

    @Test func copiesRequests() {
        let request = NetRequest(id: "1", method: "POST", url: "https://shop.test/api/checkout?x=1", status: 500, kind: "fetch",
                                 headers: [["content-type", "application/json"], ["cookie", "secret=1"]], body: #"{"note":"it's"}"#)
        #expect(request.path == "/api/checkout?x=1")
        #expect(request.failed)
        let curl = request.curl
        #expect(curl.hasPrefix("curl 'https://shop.test/api/checkout?x=1'"))
        #expect(curl.contains("-H 'content-type: application/json'"))
        #expect(!curl.contains("secret"))
        #expect(curl.contains(#"--data-raw '{"note":"it'\''s"}'"#))
        #expect(!curl.contains("-X POST"))
        let swift = request.swift
        #expect(swift.contains(#"request.httpMethod = "POST""#))
        #expect(swift.contains(#"request.httpBody = Data("{\"note\":\"it's\"}".utf8)"#))
        #expect(!swift.contains("secret"))
        #expect(NetRequest(id: "2", method: "DELETE", url: "https://a.test/x").curl.contains("-X DELETE"))
    }

    @Test func reportListsErrorsAndFailures() {
        let snapshot = DevSnapshot(url: "http://localhost:5173/", entries: [
            DevEntry(id: "a", level: .log, message: "ready"),
            DevEntry(id: "b", level: .error, message: "TypeError: cart.items is undefined", source: "checkout.js:42"),
        ], requests: [
            NetRequest(id: "1", method: "POST", url: "http://localhost:5173/api/checkout", status: 500, milliseconds: 212),
            NetRequest(id: "2", url: "http://localhost:5173/app.js", status: 200),
        ])
        let report = snapshot.report()
        #expect(report.contains("cart.items is undefined (checkout.js:42)"))
        #expect(report.contains("In plain words"))
        #expect(report.contains("POST http://localhost:5173/api/checkout → 500 (212 ms)"))
        #expect(!report.contains("app.js"))
        #expect(!report.contains("ready"))
    }
}
