import Foundation
import Testing
@testable import KeaCore

/// Icons that a page holds itself, in place of a file on its site.
struct InlinePictureTests {
    private func text(_ address: String) -> String? { InlinePicture.data(from: address).map { String(decoding: $0, as: UTF8.self) } }

    @Test func aDrawingHalfWrittenInCodes() {
        // Spaces and quotes as they are beside %3C: how many sites write it.
        #expect(text("data:image/svg+xml;utf8,%3Csvg viewBox='0 0 9 9'%3E%3Crect fill='%230176d3'/%3E%3C/svg%3E") == "<svg viewBox='0 0 9 9'><rect fill='#0176d3'/></svg>")
    }

    @Test(arguments: [
        ("data:image/svg+xml,<svg/>", "<svg/>"),
        ("DATA:Image/SVG+xml;charset=utf-8,%3csvg/%3E", "<svg/>"),
        ("data:image/svg+xml,%3Csvg a='50%'/%3E", "<svg a='50%'/>"),
        ("data:image/svg+xml,<svg/>#part", "<svg/>"),
        ("data:image/png;base64,S2Vh", "Kea"),
        ("data:image/png;base64,S2VhIQ", "Kea!"),
        ("data:image/png; base64,S2VhIQ%3D%3D", "Kea!"),
    ])
    func read(address: String, holds: String) { #expect(text(address) == holds) }

    @Test(arguments: ["", "data:", "data:,", "data:image/png;base64,", "data:image/png;base64,***", "data:image/svg+xml", "data:text/html,<b>hi</b>",
                      "data:image/svg+xml,", "https://example.com/data:image/png,x"])
    func notAPicture(address: String) { #expect(InlinePicture.data(from: address) == nil) }

    @Test func aHugeOneIsLeftAlone() {
        #expect(InlinePicture.data(from: "data:image/svg+xml," + String(repeating: "a", count: InlinePicture.longest)) == nil)
    }
}
