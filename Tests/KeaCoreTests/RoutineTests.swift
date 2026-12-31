import Foundation
import Testing
@testable import KeaCore

@Suite struct RoutineTests {
    private func file() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("kea-routines-\(UUID().uuidString)/routines.json")
    }

    @Test func savesFindsAndKeepsNamesApart() throws {
        let url = file()
        let store = RoutineStore(file: url)
        let first = store.save(Routine(name: "Morning news", prompt: "Sum up the top 5 stories on this page"))
        let second = store.save(Routine(name: "morning news", prompt: "Something else"))
        #expect(second.name == "morning news 2")
        #expect(store.find("MORNING NEWS")?.id == first.id)
        #expect(store.find(second.id)?.prompt == "Something else")
        store.markRun(first.id)
        // A new store reads the same file.
        let again = RoutineStore(file: url)
        #expect(again.routines.count == 2)
        #expect(again.find("Morning news")?.runs == 1)
        again.remove(first.id)
        #expect(RoutineStore(file: url).routines.map(\.name) == ["morning news 2"])
    }

    @Test func namesAndLinks() {
        #expect(Routine.suggestedName(for: "find cheap flights to Tokyo for next month please") == "Find cheap flights to Tokyo for…")
        #expect(Routine.suggestedName(for: "sum up this page.") == "Sum up this page")
        let routine = Routine(name: "Morning news / UK", prompt: "x")
        #expect(routine.link == "kea://routine/Morning%20news%20%2F%20UK")
        #expect(KeaLink(URL(string: routine.link)!) == .routine("Morning news / UK"))
    }

    @Test func parsesLinks() {
        #expect(KeaLink(URL(string: "kea://desk/Work")!) == .desk("Work"))
        #expect(KeaLink(URL(string: "kea://open?url=https%3A%2F%2Fapple.com%2Fmac")!) == .open(URL(string: "https://apple.com/mac")!))
        #expect(KeaLink(URL(string: "kea://open?url=javascript:alert(1)")!) == nil)
        #expect(KeaLink(URL(string: "kea://search?q=cotton%20paper")!) == .search("cotton paper"))
        #expect(KeaLink(URL(string: "kea://history")!) == .history(""))
        #expect(KeaLink(URL(string: "kea://routine/")!) == nil)
        #expect(KeaLink(URL(string: "https://kea.app/desk/Work")!) == nil)
    }

    @Test func aPageCanAskKeaToOpenItsNest() throws {
        let share = "https://kea.example/n/AAAAAAAAAAAAAAAAAAAAAA#BBBBBBBBBBBBBBBBBBBBBB"
        let coded = try #require(share.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let url = try #require(URL(string: "kea:nest?link=" + coded))
        guard case .nest(let link)? = KeaLink(url) else { Issue.record("not a Nest link"); return }
        #expect(link.absoluteString == share)
        for bad in ["kea:nest", "kea:nest?link=", "kea:nest?link=file%3A%2F%2F%2Fetc%2Fhosts", "kea:nest?link=javascript%3Aalert(1)"] {
            if case .nest? = URL(string: bad).flatMap({ KeaLink($0) }) { Issue.record("\(bad) was taken") }
        }
    }
}
