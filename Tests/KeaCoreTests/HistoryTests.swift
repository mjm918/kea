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

    // MARK: Profiles

    /// The same mailbox address in two profiles, each with its own title and words.
    @Test func offersOnlyWhatWasSeenInTheProfile() throws {
        let h = try store()
        let now = Date(), inbox = "https://mail.example/inbox"
        h.record(url: inbox, title: "Zebra Mail - work", desk: "Work", profile: "w", time: now.addingTimeInterval(-60))
        h.setText(url: inbox, title: "Zebra Mail - work", text: "Quarterly giraffe numbers", profile: "w")
        h.record(url: inbox, title: "Zebra Mail - home", desk: "Home", profile: "h", time: now)
        h.setText(url: inbox, title: "Zebra Mail - home", text: "Holiday penguin pictures", profile: "h")
        h.record(url: "https://zebra.example/", title: "Zebra site", desk: "Work", profile: "w", time: now.addingTimeInterval(-120))

        #expect(h.offers(for: "zebra", in: "h").map(\.title) == ["Zebra Mail - home"])
        #expect(Set(h.offers(for: "zebra", in: "w").map(\.title)) == ["Zebra Mail - work", "Zebra site"])
        #expect(h.offers(for: "zebra", in: "other").isEmpty)
        #expect(h.completions(for: "zeb", in: "h").isEmpty)
        #expect(h.completions(for: "zeb", in: "w").first?.address == "zebra.example")
        // Words on the page: neither profile sees the other's.
        if h.hasWordSearch {
            #expect(h.offers(for: "giraffe", in: "h").isEmpty)
            #expect(h.offers(for: "giraffe", in: "w").first?.snippet.contains("giraffe") == true)
            #expect(h.offers(for: "penguin", in: "w").isEmpty)
            #expect(h.offers(for: "penguin", in: "h").count == 1)
            // Without a profile all of it is found, as in the History sheet.
            #expect(h.search("giraffe").count == 1 && h.search("penguin").count == 1)
        }
    }

    @Test func oldVisitsGetTheProfileOfTheirDesk() throws {
        let h = try store()
        h.record(url: "https://zebra.example/work", title: "Zebra work", desk: "Work", time: Date().addingTimeInterval(-60))
        h.setText(url: "https://zebra.example/work", title: "Zebra work", text: "giraffe numbers")
        h.record(url: "https://zebra.example/gone", title: "Zebra gone", desk: "Deleted desk", time: Date())
        #expect(h.offers(for: "zebra", in: "w").isEmpty)
        h.adopt(["Work": "w", "Home": "h"])
        #expect(h.offers(for: "zebra", in: "w").map(\.title) == ["Zebra work"])
        #expect(h.offers(for: "zebra", in: "h").isEmpty)
        if h.hasWordSearch {
            #expect(h.offers(for: "giraffe", in: "w").count == 1)
            #expect(h.offers(for: "giraffe", in: "h").isEmpty)
        }
        #expect(h.search("zebra").count == 2, "History itself still has every page")
    }

    /// Clearing or deleting in one profile takes its words, and leaves the other's.
    @Test func wordsGoWithTheProfilesLastVisit() throws {
        let h = try store()
        guard h.hasWordSearch else { return }
        let url = "https://mail.example/inbox", now = Date()
        h.record(url: url, title: "Mail", desk: "Work", profile: "w", time: now.addingTimeInterval(-7200))
        h.setText(url: url, title: "Mail", text: "giraffe numbers", profile: "w")
        let home = h.record(url: url, title: "Mail", desk: "Home", profile: "h", time: now.addingTimeInterval(-30))
        h.setText(url: url, title: "Mail", text: "penguin pictures", profile: "h")
        h.delete(id: home)
        #expect(h.offers(for: "penguin").isEmpty && h.search("penguin").isEmpty)
        #expect(h.offers(for: "giraffe", in: "w").count == 1)

        h.record(url: url, title: "Mail", desk: "Home", profile: "h", time: now)
        h.setText(url: url, title: "Mail", text: "penguin pictures", profile: "h")
        h.clear(since: now.addingTimeInterval(-3600))
        #expect(h.search("penguin").isEmpty)
        #expect(h.offers(for: "giraffe", in: "w").count == 1)
    }

    /// The History page: its list, its search and its Clear keep to one profile.
    @Test func historyIsReadAndClearedByProfile() throws {
        let h = try store()
        let url = "https://mail.example/inbox", now = Date()
        for (i, (desk, profile, words)) in [("Work", "w", "giraffe"), ("Home", "h", "penguin"), ("Old desk", "gone", "walrus")].enumerated() {
            let time = now.addingTimeInterval(-7200 + Double(i))
            h.record(url: url, title: "Mail \(desk)", desk: desk, profile: profile, time: time)
            h.setText(url: url, title: "Mail \(desk)", text: words, profile: profile)
            h.record(url: "https://\(profile).example/", title: "Site \(desk)", desk: desk, profile: profile, time: now.addingTimeInterval(-60 + Double(i)))
        }
        let known = HistoryStore.Scope.outside(["w", "h"])
        #expect(h.recent(in: .profile("w")).map(\.desk) == ["Work", "Work"])
        #expect(h.recent(in: known).map(\.desk) == ["Old desk", "Old desk"])
        #expect(h.recent().count == 6)
        #expect(h.search("mail", in: .profile("h")).map(\.desk) == ["Home"])
        #expect(h.search("", in: .profile("h")).allSatisfy { $0.desk == "Home" })
        if h.hasWordSearch {
            #expect(h.search("giraffe", in: .profile("h")).isEmpty)
            #expect(h.search("giraffe", in: .profile("w")).count == 1)
            #expect(h.search("walrus", in: known).count == 1)
            #expect(h.search("giraffe", in: known).isEmpty)
        }

        h.clear(since: now.addingTimeInterval(-3600), in: .profile("w"))
        #expect(h.recent(in: .profile("w")).map(\.url) == [url])
        #expect(h.recent().count == 5)
        h.clear(in: .profile("w"))
        #expect(h.recent(in: .profile("w")).isEmpty && h.recent().count == 4)
        if h.hasWordSearch {
            #expect(h.search("giraffe").isEmpty)
            #expect(h.search("penguin", in: .profile("h")).count == 1)
        }
        h.clear(in: known)
        #expect(h.recent().map(\.desk) == ["Home", "Home"])
        h.clear()
        #expect(h.count == 0 && h.search("penguin").isEmpty)
    }

    /// Clearing the pages of a desk that is gone must not hand their words to a desk that saw the same address.
    @Test func clearedWordsDoNotPassToAnotherProfile() throws {
        let h = try store()
        guard h.hasWordSearch else { return }
        let url = "https://mail.example/inbox", now = Date()
        h.record(url: url, title: "Mail", desk: "Work", profile: "w", time: now.addingTimeInterval(-7200))
        let old = h.record(url: url, title: "Mail", desk: "Old name", time: now.addingTimeInterval(-60))
        h.setText(url: url, title: "Mail", text: "walrus")
        #expect(h.search("walrus", in: .outside(["w"])).count == 1)
        h.clear(since: now.addingTimeInterval(-30), in: .outside(["w"]))
        #expect(h.search("walrus", in: .profile("w")).isEmpty)
        h.delete(id: old)
        #expect(h.search("walrus").isEmpty && h.offers(for: "walrus", in: "w").isEmpty)
        #expect(h.recent(in: .profile("w")).count == 1)
    }

    /// Words kept by an older version belong to the page's last visit. They must not pass to another profile.
    @Test func oldWordsDoNotMoveToAnotherProfile() throws {
        let h = try store()
        guard h.hasWordSearch else { return }
        let url = "https://mail.example/inbox", now = Date()
        h.record(url: url, title: "Mail", desk: "Home", time: now.addingTimeInterval(-7200))
        let work = h.record(url: "https://other.example/", title: "", desk: "Work", time: now.addingTimeInterval(-3600))
        h.delete(id: work)
        let last = h.record(url: url, title: "Mail", desk: "Work", time: now.addingTimeInterval(-60))
        h.setText(url: url, title: "Mail", text: "giraffe numbers")
        h.adopt(["Work": "w", "Home": "h"])
        #expect(h.offers(for: "giraffe", in: "w").count == 1)
        #expect(h.offers(for: "giraffe", in: "h").isEmpty)
        h.delete(id: last)
        #expect(h.offers(for: "giraffe", in: "h").isEmpty)
        #expect(h.search("giraffe").isEmpty)
    }

    @Test func importingAgainGivesOldVisitsTheirProfile() throws {
        let h = try store()
        let visits = [ImportedVisit(url: "https://zebra.example/", title: "Zebra", time: Date().addingTimeInterval(-9000))]
        #expect(h.importVisits(visits, desk: "Old name") == 1)
        #expect(h.importVisits(visits, desk: "Work", profile: "w") == 0)
        #expect(h.count == 1)
        #expect(h.offers(for: "zebra", in: "w").count == 1)
        #expect(h.importVisits(visits, desk: "Work", profile: "w") == 0)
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

@Suite struct HistorySyncTests {
    private func store() throws -> HistoryStore {
        try HistoryStore(path: FileManager.default.temporaryDirectory.appendingPathComponent("kea-history-\(UUID().uuidString)/history.sqlite"))
    }

    @Test func anHourGoesAcrossAndBack() throws {
        let one = try store(), two = try store()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        one.record(url: "https://a.com/", title: "A", desk: "Work", profile: "main", time: start.addingTimeInterval(1.2345))
        one.record(url: "https://b.com/", title: "B", desk: "Work", profile: "x", time: start.addingTimeInterval(700))
        one.record(url: "https://c.com/", title: "C", desk: "Work", profile: "x", time: start.addingTimeInterval(5000))
        two.setText(url: "https://z.com/", title: "Z", text: "zebra words")
        two.record(url: "https://z.com/", title: "Z", desk: "Home", time: start.addingTimeInterval(30))
        let hours = one.hours(since: start.addingTimeInterval(-10))
        #expect(hours.count == 2)
        for (hour, visits) in hours { two.setHour(hour, visits.objectValue ?? [:]) }
        // The same on both, and what was only on the second is gone: it was made like the first.
        #expect(two.hours(since: start.addingTimeInterval(-10)) == hours)
        #expect(two.search("zebra").isEmpty)
        #expect(two.recent().map(\.title) == ["C", "B", "A"])
        // Again changes nothing.
        let ids = two.recent().map(\.id)
        for (hour, visits) in hours { two.setHour(hour, visits.objectValue ?? [:]) }
        #expect(two.recent().map(\.id) == ids)
        two.setHour(HistoryStore.hour(start), [:])
        #expect(two.recent().map(\.title) == ["C"])
    }

    @Test func aCopyHoldsEverything() throws {
        let one = try store()
        one.record(url: "https://a.com/", title: "It's", desk: "Work")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("kea's copy \(UUID().uuidString).sqlite")
        #expect(one.copy(to: file))
        #expect(try HistoryStore(path: file).recent().first?.title == "It's")
    }
}
