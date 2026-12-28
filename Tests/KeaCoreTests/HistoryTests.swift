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

    /// Eight addresses of one page used to fill the list and then fold into a single row.
    @Test func offersAFullListWhenOnePageHasManyAddresses() throws {
        let h = try store()
        let now = Date()
        for n in 0..<40 {
            h.record(url: "https://video.site/watch?v=\(n)", title: "(\(n)) Video Home", desk: "", time: now.addingTimeInterval(-Double(n)))
        }
        for n in 0..<12 {
            h.record(url: "https://blog.site/video-\(n)", title: "Video tips \(n)", desk: "", time: now.addingTimeInterval(-86_400 - Double(n)))
        }
        let found = h.offers(for: "video", limit: 8, now: now)
        #expect(found.count == 8)
        #expect(found.filter { $0.title.contains("Video Home") }.map(\.url) == ["https://video.site/watch?v=0"])
    }

    @Test func offersWhatIsUsedMostFirst() throws {
        let h = try store()
        let now = Date()
        for n in (0..<20).reversed() { h.record(url: "https://pay.example/home", title: "Payroll", desk: "", time: now.addingTimeInterval(-86_400 * Double(n) - 7200)) }
        h.record(url: "https://news.example/payroll-tax", title: "Payroll tax news", desk: "", time: now.addingTimeInterval(-60))
        #expect(h.offers(for: "payroll", now: now).map(\.url) == ["https://pay.example/home", "https://news.example/payroll-tax"])
        // One letter is enough, and the site that starts with it leads.
        h.record(url: "https://zebra.example/", title: "Stripes", desk: "", time: now.addingTimeInterval(-3600))
        h.record(url: "https://other.example/zoo", title: "Zoo", desk: "", time: now)
        #expect(h.offers(for: "z", now: now).first?.url == "https://zebra.example/")
        #expect(h.offers(for: "  ", now: now).isEmpty)
        #expect(h.offers(for: "nothing like it", now: now).isEmpty)
    }

    /// A page noted as "New Tab" before it had told its name was offered twice, once by each name.
    @Test func offersAPageOnceAndByItsOwnName() throws {
        let h = try store()
        let now = Date()
        h.record(url: "https://board.example/zebra", title: "Zebra Board", desk: "", time: now.addingTimeInterval(-7200))
        h.setText(url: "https://board.example/zebra", title: "Zebra Board", text: "Zebra tasks for this week.")
        h.record(url: "https://other.example/", title: "Other", desk: "", time: now.addingTimeInterval(-3600))
        h.record(url: "https://board.example/zebra", title: "New Tab", desk: "", time: now)
        // Two pages of one site without a name are two pages.
        h.record(url: "https://board.example/zebra/two", title: "New Tab", desk: "", time: now.addingTimeInterval(-60))
        let found = h.offers(for: "zebra")
        #expect(found.map(\.url).sorted() == ["https://board.example/zebra", "https://board.example/zebra/two"])
        #expect(found.first { $0.url.hasSuffix("zebra") }?.title == "Zebra Board")
        #expect(found.first { $0.url.hasSuffix("two") }?.title == "")
    }

    @Test func offersPagesByTheWordsOnThem() throws {
        let h = try store()
        h.record(url: "https://paper.shop/item/7", title: "Shop", desk: "Studio")
        h.setText(url: "https://paper.shop/item/7", title: "Shop", text: "Handmade cotton paper, 300 gsm, cold pressed.")
        guard h.hasWordSearch else { return }
        #expect(h.offers(for: "cold pressed").first?.snippet.contains("⟨") == true)
        #expect(h.offers(for: "shop").count == 1, "found by its title and by its words, shown once")
    }
}
