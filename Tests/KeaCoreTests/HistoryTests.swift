import Foundation
import Testing
@testable import KeaCore

@Suite struct HistoryTests {
    private func store() throws -> HistoryStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kea-history-\(UUID().uuidString)")
        return try HistoryStore(path: dir.appendingPathComponent("history.sqlite"))
    }

    @Test func recordsAndMergesRepeats() throws {
        let h = try store()
        let now = Date()
        h.record(url: "https://a.com/", title: "A", desk: "Work", time: now.addingTimeInterval(-3600))
        h.record(url: "https://b.com/", title: "B", desk: "Work", time: now.addingTimeInterval(-60))
        // The same page again within ten minutes moves the visit.
        h.record(url: "https://b.com/", title: "B again", desk: "Work", time: now)
        #expect(h.count == 2)
        let recent = h.recent()
        #expect(recent.first?.title == "B again")
        #expect(recent.first?.host == "b.com")
    }

    @Test func findsByTitleAndByWordsOnThePage() throws {
        let h = try store()
        h.record(url: "https://paper.shop/item/7", title: "Shop", desk: "Studio")
        h.setText(url: "https://paper.shop/item/7", title: "Shop", text: "Handmade cotton paper, 300 gsm, cold pressed.")
        h.record(url: "https://news.site/cotton", title: "Cotton prices rise", desk: "Reading")

        let byTitle = h.search("cotton prices")
        #expect(byTitle.first?.url == "https://news.site/cotton")

        let byWords = h.search("cotton paper")
        #expect(byWords.contains { $0.url == "https://paper.shop/item/7" })
        if h.hasWordSearch {
            let hit = byWords.first { $0.url == "https://paper.shop/item/7" }
            #expect(hit?.snippet.contains("⟨cotton⟩") == true)
            // Word stems and the start of a word match too.
            #expect(h.search("pres").contains { $0.url == "https://paper.shop/item/7" })
        }
    }

    @Test func deleteAndClear() throws {
        let h = try store()
        let id = h.record(url: "https://x.com/", title: "X", desk: "")
        h.setText(url: "https://x.com/", title: "X", text: "secret words")
        h.delete(id: id)
        #expect(h.count == 0)
        #expect(h.search("secret").isEmpty)
        h.record(url: "https://old.com/", title: "Old", desk: "", time: Date().addingTimeInterval(-86_400 * 3))
        h.record(url: "https://new.com/", title: "New", desk: "")
        h.clear(since: Date().addingTimeInterval(-3600))
        #expect(h.recent().map(\.url) == ["https://old.com/"])
        #expect(h.search("", days: 1).isEmpty)
        h.clear()
        #expect(h.count == 0)
    }
}
