import Foundation
import Testing
@testable import KeaCore

@Suite struct NestShareTests {
    private let server = URL(string: "https://nest.example")!

    // MARK: The link

    @Test func aLinkIsReadBackAsItWasMade() throws {
        let share = NestShare(nest: "abc", server: server)
        let link = try #require(NestLink(share.link.url, servers: [server]))
        #expect(link == share.link)
        #expect(link.url.absoluteString.hasPrefix("https://nest.example/n/"))
        #expect(link.url.fragment?.count == 22 && link.url.lastPathComponent.count == 22)
        #expect(share.seal?.nest == link.id)
    }

    @Test func onlyALinkOfAKnownServerIsOne() throws {
        let link = NestShare(nest: "abc", server: server).link.url
        #expect(NestLink(link, servers: [URL(string: "https://other.example")!]) == nil)
        #expect(NestLink(link, servers: [URL(string: "http://nest.example")!]) == nil)
        for text in ["https://nest.example/n/abc#def", "https://nest.example/n/", link.absoluteString.components(separatedBy: "#")[0], link.absoluteString + "x",
                     link.absoluteString.replacingOccurrences(of: "/n/", with: "/m/"), link.absoluteString.replacingOccurrences(of: "#", with: "?a=b#")] {
            #expect(NestLink(URL(string: text)!, servers: [server]) == nil, "\(text)")
        }
        // A server of one's own may sit under a path, and on a port.
        let own = URL(string: "http://127.0.0.1:8080/kea")!, there = NestShare(nest: "abc", server: own).link
        #expect(NestLink(there.url, servers: [server, own]) == there)
    }

    // MARK: The lock

    @Test func whatIsLockedOpensOnlyWithTheLinkAndUnderItsName() throws {
        let link = NestShare(nest: "a", server: server).link, keys = NestKeys(link), other = NestKeys(NestShare(nest: "a", server: server).link)
        let name = keys.name("doc"), sealed = try keys.close(Data("hello".utf8), name: name)
        #expect(try keys.open(sealed, name: name) == Data("hello".utf8))
        #expect(throws: SyncError.locked) { try keys.open(sealed, name: keys.name("web")) }
        #expect(throws: SyncError.locked) { try other.open(sealed, name: name) }
        var broken = sealed
        broken[20] ^= 1
        #expect(throws: SyncError.locked) { try keys.open(broken, name: name) }
        #expect(name.count == 40 && name != other.name("doc") && name != keys.name("web"))
    }

    @Test func wordsBetweenPeopleAreCutAndChecked() throws {
        var hi = NestSaying(.ask, who: "a1")
        hi.name = "  Mi\u{202E}ra\n of   Northlight with a very long name indeed"
        hi.seal = Data(count: 32)
        let read = try #require(NestSaying.read(try hi.data()))
        #expect(read.name == "Mira of Northlight with a very" && read.t == .ask && read.seal?.count == 32)
        var far = NestSaying(.point, who: "a1")
        far.x = 1e9
        #expect(NestSaying.read(try far.data()) == nil)
        hi.seal = Data(count: 31)
        #expect(NestSaying.read(try hi.data()) == nil)
        #expect(NestSaying.read(Data(#"{"who":"x","t":"sing"}"#.utf8))?.t == .other)
        #expect(NestSaying.read(Data(#"{"who":"","t":"here"}"#.utf8)) == nil)
        #expect(NestSaying.read(Data(repeating: 32, count: 3000)) == nil)
    }

    // MARK: What a web page shows

    private func nest() -> Nest {
        var nest = Nest(desk: "d", blocks: [NestBlock(.title, runs: [NestRun("Plan")]), NestBlock(.text, runs: [NestRun("See "), NestRun("the list", [.bold], link: "https://a.example/?token=abcdef123"), NestRun("bad", link: "javascript:alert(1)")]), NestBlock(.todo, runs: [NestRun("Milk")])])
        nest.pieces = [NestPiece(.live, x: 300, y: 40, w: 320, h: 200), NestPiece(.sheet, x: -300, y: 40, w: 288, h: 84), NestPiece(.picture, x: 0, y: 900, w: 100, h: 80), NestPiece(.live, x: 300, y: 340, w: 320, h: 200)]
        nest.pieces[0].url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        nest.pieces[1].cells = [["Item", "Price"], ["Mug", "12"], ["Total", "=SUM(B2:B2)"]]
        nest.pieces[2].file = "x.png"
        nest.pieces[3].url = "http://localhost:3000/"
        nest.arrows = [NestArrow(from: .init(piece: nest.pieces[0].id), to: .init(block: nest.blocks[2].id))]
        return nest
    }

    @Test func aPageForTheWebHasEverythingWorkedOut() throws {
        let nest = nest(), page = NestWeb.page(nest) { "rec-" + $0 }
        #expect(page["title"]?.stringValue == "Plan")
        let runs = page["blocks"]?.arrayValue?[1]["r"]?.arrayValue
        #expect(runs?[1]["l"]?.stringValue?.hasPrefix("https://a.example") == true && runs?[2]["l"] == nil, "only links a page may hold")
        let pieces = try #require(page["pieces"]?.arrayValue)
        #expect(pieces[0]["frame"]?.stringValue == "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ")
        #expect(pieces[1]["rows"]?.arrayValue?.last?.arrayValue?.last?["t"]?.stringValue == "12")
        #expect(pieces[2]["img"]?.stringValue == "rec-x.png")
        #expect(pieces[3]["frame"] == nil && pieces[3]["url"]?.stringValue == "http://localhost:3000/")
        #expect(page["arrows"]?.arrayValue?.first?["to"]?["b"]?.stringValue == nest.blocks[2].id)
        #expect(page.serialized().contains("\"desk\"") == false)
        // A picture that is not shared is not named.
        #expect(NestWeb.page(nest) { _ in nil }["pieces"]?.arrayValue?[2]["img"] == nil)
        #expect(NestWeb.page(nest, name: { $0 }, refuses: [nest.pieces[0].url])["pieces"]?.arrayValue?[0]["frame"] == nil)
    }

    @Test func aSiteSaysWhetherItMayBeShownInside() {
        #expect(NestWeb.refuses(options: "SAMEORIGIN", policy: nil))
        #expect(NestWeb.refuses(options: "deny", policy: nil))
        #expect(!NestWeb.refuses(options: nil, policy: "default-src 'self'"))
        #expect(NestWeb.refuses(options: nil, policy: "default-src *; frame-ancestors 'self' https://a.example"))
        #expect(!NestWeb.refuses(options: "DENY", policy: "frame-ancestors *"))
        #expect(!NestWeb.refuses(options: nil, policy: nil))
    }

    @Test func aSitesOwnFileStaysOnThatSite() {
        func file(_ text: String) -> String? { NestWeb.file("/favicon.ico", onSiteOf: URL(string: text)!)?.absoluteString }
        #expect(file("https://u:p@a.example:8080/x/y?q=1#z") == "https://a.example/favicon.ico")
        #expect(file("http://localhost:3000/a") == "http://localhost/favicon.ico" && file("http://[::1]:80/a") == "http://[::1]/favicon.ico")
        #expect(file("https://xn--bcher-kva.example/") == "https://xn--bcher-kva.example/favicon.ico")
        for bad in ["http://192.168.1.1%2f.example.com/", "http://192.168.1.1%3f.example.com/", "http://192.168.1.1%23.example.com/", "http://a%40127.0.0.1/", "http://..%2f..%2fx/", "http://a%5cb.example/",
                    "http://a%20b.example/", "file:///etc/hosts", "mailto:ana@a.example"] {
            if let url = URL(string: bad) { #expect(NestWeb.file("/favicon.ico", onSiteOf: url) == nil, "\(bad)") }
        }
    }

    @Test func addressesThatShouldStayHomeAreFound() {
        for text in ["http://192.168.1.1%2f.example.com/", "http://192.168.1.1%3f.example.com/", "http://a%40127.0.0.1/", "http://192.168.1.1%23.example.com/", "http://localhost:3000/a", "http://127.0.0.1", "http://192.168.1.4/", "http://10.0.0.2", "http://172.20.1.1", "http://printer.local", "http://nas/", "http://[::1]:80/", "http://[fd00::1]/", "http://2130706433/",
                     "http://localhost./", "http://router.local./", "http://127.1/", "http://0x7f.0.0.1/", "http://0177.0.0.1/", "http://[0:0:0:0:0:0:0:1]/", "http://[::ffff:192.168.1.4]/",
                     "http://[::127.0.0.1]/", "http://[fe80::1]/", "http://[64:ff9b::7f00:1]/", "http://0/", "http://169.254.169.254/latest"] {
            #expect(NestWeb.risk(text) == .near, "\(text)")
        }
        for text in ["https://a.example/?token=abcdef123", "https://u:p@a.example/", "https://a.example/#access_token=abcdef1", "https://a.example/x?s=9f8e7d6c5b4a39281706f5e4d3c2b1a0ff", "https://a.example/?X-Amz-Signature=0123456789"] {
            #expect(NestWeb.risk(text) == .key, "\(text)")
        }
        for text in ["https://a.example/", "https://a.example/?q=mugs&page=2", "https://www.youtube.com/watch?v=dQw4w9WgXcQ", "https://8.8.8.8/", "https://[2606:4700::1111]/", "https://a.example./", "https://172.32.0.1/", "", "https://a.example/#part=two"] {
            #expect(NestWeb.risk(text) == nil, "\(text)")
        }
        #expect(NestWeb.risks(nest()).map(\.risk) == [.near, .key])
    }

    @Test func aHeldBackAddressStaysHomeAndComesBack() {
        let own = nest(), held = Set(NestWeb.risks(own).map(\.address)), out = NestWeb.holding(own, back: held)
        #expect(!SyncJSON.value(out)!.serialized().contains("localhost") && !SyncJSON.value(out)!.serialized().contains("abcdef123"))
        #expect(NestWeb.risks(out).isEmpty)
        #expect(NestWeb.restored(out, from: own, back: held) == own)
        // Somebody else wrote in the same line: their words count, the link does not come back by itself.
        var theirs = out
        theirs.blocks[1].runs[0].text = "Look at "
        let back = NestWeb.restored(theirs, from: own, back: held)
        #expect(back.blocks[1].plain.hasPrefix("Look at") && back.pieces[3].url == own.pieces[3].url)
        #expect(NestWeb.page(out) { $0 }["pieces"]?.arrayValue?[3]["held"]?.boolValue == true)
    }

    @Test func aHeldBackAddressIsNotInTheWordsEither() {
        var own = nest()
        let key = "https://a.example/?token=abcdef123", home = "http://192.168.1.4/admin"
        own.blocks[0].runs = [NestRun("Plan \(home)")]
        // Pasted as it is, without its https://, half of it bold, written out in a sentence, and one the owner wrote as "Not shared".
        own.blocks[1].runs = [NestRun(key, link: key), NestRun(" and "), NestRun("a.example/?token=abcdef123", link: key)]
        own.blocks[2].runs = [NestRun("Open http://192.168"), NestRun(".1.4/admin", [.bold]), NestRun(", then ask Ana. Not shared yet, not shared later")]
        own.pieces[1].cells = [["Where", home], ["Two", "see \(key)."], ["Total", "=SUM(B2:B2)"]]
        own.pieces[2].title = "From \(home)"
        own.pieces[3].text = key.uppercased()
        own.arrows[0].text = home
        let held = Set(NestWeb.risks(own).map(\.address)), out = NestWeb.holding(own, back: held), text = SyncJSON.value(out)!.serialized().lowercased()
        #expect(!text.contains("abcdef123") && !text.contains("192.168") && !text.contains("localhost"), "\(text)")
        #expect(NestWeb.risks(out).isEmpty && out.blocks[2].plain == "Open Not shared, then ask Ana. Not shared yet, not shared later")
        #expect(NestWeb.restored(out, from: own, back: held) == own)
        // Somebody writes in the same line, and in the same sheet: the owner still has the address.
        var theirs = out
        theirs.blocks[2].runs = [NestRun("Please open Not shared, then ask Tom. Not shared yet, not shared later")]
        theirs.pieces[1].cells?[0][0] = "Place"
        let back = NestWeb.restored(theirs, from: own, back: held)
        #expect(back.blocks[2].plain == "Please open \(home), then ask Tom. Not shared yet, not shared later")
        #expect(back.pieces[1].cells?[0] == ["Place", home] && back.pieces[1].cells?[1][1] == "see \(key).")
        // Words that stand for an address somewhere else do not bring it out.
        theirs.arrows[0].text = "Not shared, Not shared"
        #expect(NestWeb.restored(theirs, from: own, back: held).arrows[0].text == "Not shared, Not shared")
        // Somebody glues letters to the words that stand for it. It comes back to the owner, and does not go out again.
        for trick in ["xNot shared", "https://example.com/Not shared", "Not shared.evil.example", "fileNot sharedx"] {
            var bad = NestWeb.holding(own, back: held)
            bad.arrows[0].text = trick
            bad.pieces[1].cells?[0][1] = trick
            let here = NestWeb.restored(bad, from: own, back: held), again = SyncJSON.value(NestWeb.holding(here, back: held))!.serialized()
            #expect(here.arrows[0].text.contains(home) && !again.contains("192.168"), "\(trick)")
        }
        // Nor when they make a picture out of a page that was held back.
        var page = own
        page.pieces[0] = NestPiece(.live, id: own.pieces[0].id, x: 0, y: 0, w: 300, h: 200, url: home, title: "Inbox (3)")
        var turned = NestWeb.holding(page, back: held)
        #expect(NestWeb.restored(turned, from: page, back: held).pieces[0].title == "Inbox (3)")
        turned.pieces[0].kind = .picture
        let after = NestWeb.restored(turned, from: page, back: held)
        #expect(after.pieces[0].url.isEmpty && !SyncJSON.value(NestWeb.holding(after, back: held))!.serialized().contains("Inbox"))
        #expect(NestWeb.addresses(in: "xhttps://a.example/http://localhost:1/x.") == ["https://a.example/http://localhost:1/x", "http://localhost:1/x"])
        // What the owner lets out stays in the words.
        #expect(NestWeb.holding(own, back: held.filter { !$0.lowercased().contains("abcdef123") }).blocks[1].plain.contains("abcdef123"))
    }

    @Test func whatIsOnlyTheOwnersStaysHomeAndComesBack() {
        var own = nest()
        own.pieces[0].title = "Inbox (3) – ana"
        own.pieces[2].url = "https://intranet.example/ana/photos"
        let out = NestWeb.holding(own, back: []), text = SyncJSON.value(out)!.serialized()
        #expect(!text.contains("Inbox") && !text.contains("intranet"))
        #expect(NestWeb.restored(out, from: own, back: []) == own)
        // Another website or another picture in the same place does not get the old one's words.
        var theirs = out
        theirs.pieces[0].url = "https://b.example/"
        theirs.pieces[2].file = "y.png"
        let back = NestWeb.restored(theirs, from: own, back: [])
        #expect(back.pieces[0].title.isEmpty && back.pieces[2].url.isEmpty)
    }

    @Test func aPageThatSaysSomethingElseIsFound() throws {
        let nest = nest(), name = { (file: String) in "rec-" + file }
        func read(_ page: JSONValue) throws -> JSONValue { try JSONValue.parse(Data(page.serialized().utf8)) }
        let page = try read(NestWeb.page(nest, name: name))
        #expect(NestWeb.says(page, nest, name: name))
        #expect(NestWeb.says(try read(NestWeb.page(nest, name: name, refuses: [nest.pieces[0].url])), nest, name: name), "which sites are live may differ")
        #expect(NestWeb.says(try read(NestWeb.page(nest) { _ in nil }), nest, name: name), "a picture may be missing")
        func changed(_ work: (inout [String: JSONValue]) -> Void) throws -> JSONValue {
            var out = try #require(page.objectValue), pieces = try #require(out["pieces"]?.arrayValue), one = try #require(pieces[0].objectValue)
            work(&one)
            pieces[0] = .object(one)
            out["pieces"] = .array(pieces)
            return .object(out)
        }
        #expect(!NestWeb.says(try changed { $0["frame"] = "https://evil.example/" }, nest, name: name))
        #expect(!NestWeb.says(try changed { $0["url"] = "https://evil.example/" }, nest, name: name))
        var other = nest
        other.blocks[0].runs = [NestRun("Another plan")]
        #expect(!NestWeb.says(page, other, name: name))
        #expect(!NestWeb.says("x", nest, name: name))
    }

    // MARK: Who may write

    @Test func onlyTheOwnerCanAnswer() throws {
        let share = NestShare(nest: "a", server: server), seal = try #require(share.seal), guest = NestSeal(), nest = share.link.id
        let yes = try NestSaying.answer(true, to: guest.name, word: "w1", who: "a", seal: seal)
        let read = try #require(NestSaying.read(try yes.data()))
        #expect(read.isFromOwner(of: nest) && read.ok == true && read.seal == guest.name)
        // Somebody else signs with a key of their own, or changes what the owner wrote.
        let own = try NestSaying.answer(true, to: guest.name, word: "w1", who: "a", seal: guest)
        #expect(!own.isFromOwner(of: nest))
        for change in [{ $0.ok = false }, { $0.word = "w2" }, { $0.seal = NestSeal().name }, { $0.by = guest.name }, { $0.sign = nil }] as [(inout NestSaying) -> Void] {
            var forged = read
            change(&forged)
            #expect(!forged.isFromOwner(of: nest))
        }
        #expect(!read.isFromOwner(of: NestShare(nest: "a", server: server).link.id))
    }

    @Test func whoWasTakenBackStaysOutOnAllMacs() {
        var one = NestShare(nest: "a", server: server), two = one
        let mira = NestSeal().name, tom = NestSeal().name, ana = NestSeal().name
        one.letIn("Mira", mira); one.letIn("Tom", tom)
        two = one
        one.takeBack([mira])
        two.letIn("Ana", ana)
        for both in [one.joined(with: two), two.joined(with: one)] {
            #expect(Set(both.editors.map(\.key)) == [tom, ana] && both.out == [mira])
        }
        one.letIn("Mira", mira)
        #expect(one.editors.map(\.key) == [tom], "the old key is done for")
        two.ended = true
        #expect(one.joined(with: two).ended && two.joined(with: one).ended)
    }

    @Test func aShareFromBeforeIsStillRead() throws {
        let share = NestShare(nest: "a", server: server)
        guard case .object(var old)? = SyncJSON.value(share) else { throw SyncError.locked }
        old["out"] = nil
        #expect(SyncJSON.decode(NestShare.self, .object(old)) == share)
    }

    // MARK: What strangers write

    @Test func aNestThatIsTooMuchIsNotOpened() throws {
        var nest = nest()
        #expect(Nest.read(others: try JSONEncoder().encode(nest)) != nil)
        nest.pieces += (0...Nest.mostPieces).map { _ in NestPiece(.note) }
        let much = try JSONEncoder().encode(nest)
        #expect(!nest.fits && Nest.read(others: much) == nil)
        var drawn = self.nest()
        drawn.pieces.append(NestPiece(.drawing, strokes: [NestStroke(points: Array(repeating: 1, count: Nest.mostPoints))]))
        #expect(!drawn.fits)
        // Little to send, far too much once every row is as long as the longest: refused before it is filled up.
        let wide = Array(repeating: "x", count: NestSheet.maxColumns), rows = [wide] + Array(repeating: [String](), count: NestSheet.maxRows - 1)
        let cells = String(data: try JSONEncoder().encode(rows), encoding: .utf8)!
        func sheets(_ count: Int) -> Data { Data("{\"id\":\"a\",\"pieces\":[\((0..<count).map { "{\"id\":\"s\($0)\",\"kind\":\"sheet\",\"x\":0,\"y\":0,\"w\":200,\"h\":100,\"cells\":\(cells)}" }.joined(separator: ","))]}".utf8) }
        #expect(Nest.read(others: sheets(2))?.pieces.last?.cells?.last?.count == NestSheet.maxColumns)
        #expect(Nest.read(others: sheets(2_500)) == nil)
        #expect(Nest.read(others: Data("{}".utf8)) == nil && Nest.read(others: Data("not json".utf8)) == nil)
    }

    @Test func hugeNumbersAreCut() throws {
        var nest = nest()
        nest.pieces[0].part = [1e300, -1e300, 5, 6]
        nest.pieces[1].strokes = [NestStroke(points: [1e300, -1e300])]
        let read = try #require(Nest.read(others: try JSONEncoder().encode(nest)))
        #expect(read.pieces[0].part == [200_000, -200_000, 5, 6] && read.pieces[1].strokes?.first?.points == [20_000, -20_000])
    }

    @Test func aMarkFromOthersStaysOnCopies() throws {
        var piece = NestPiece(.live)
        #expect(!(SyncJSON.value(piece)!.serialized().contains("foreign")))
        piece.foreign = true
        #expect(SyncJSON.decode(NestPiece.self, SyncJSON.value(piece)!)?.foreign == true)
    }

    @Test func whoBroughtAPageIsRemembered() {
        let own = nest()
        var theirs = NestWeb.holding(own, back: [])
        var router = NestPiece(.live)
        router.url = "http://192.168.1.1/"
        theirs.pieces.append(router)
        theirs.pieces[0].foreign = true
        // New here: theirs. What they say about a page of the owner's does not count.
        var here = NestWeb.marking(theirs, was: own)
        #expect(here.pieces.map(\.foreign) == [false, false, false, false, true])
        // The owner changes something, it goes out without the mark, and comes back: still theirs.
        here.pieces[1].x = 9
        var out = here
        for i in out.pieces.indices { out.pieces[i].foreign = false }
        #expect(NestWeb.marking(out, was: here).pieces.map(\.foreign) == [false, false, false, false, true])
        // Another address, or another part of the same page, in a piece of the owner's is theirs too.
        out.pieces[0].url = "https://bank.example/"
        out.pieces[3].part = [10, 900, 80, 30]
        #expect(NestWeb.marking(out, was: here).pieces.map(\.foreign) == [true, false, false, true, true])
        // One the owner let out is their own.
        #expect(NestWeb.marking(theirs, was: own) { $0 == router.url }.pieces.last?.foreign == false)
    }

    // MARK: Two people in one line

    private func line(_ text: String, _ style: NestStyle = []) -> [NestRun] { [NestRun(text, style)] }
    private func said(_ base: String, _ mine: String, _ theirs: String) -> String? {
        NestMerge.words(base: line(base), mine: line(mine), theirs: line(theirs)).map { $0.map(\.text).joined() }
    }

    @Test func twoPeopleInOneLineBothKeepTheirWords() {
        #expect(said("The fox.", "The quick fox.", "The fox jumps.") == "The quick fox jumps.")
        #expect(said("The fox.", "The fox jumps.", "The quick fox.") == "The quick fox jumps.")
        #expect(said("", "one", "two") != nil)
        #expect(said("same", "same", "same!") == "same!")
        #expect(said("👩‍👩‍👧 café", "👩‍👩‍👧 big café", "👩‍👩‍👧 café ☕️") == "👩‍👩‍👧 big café ☕️")
        // Both changed the same word: one of them has to win.
        #expect(said("The red fox", "The blue fox", "The green fox") == nil)
    }

    @Test func bothSidesComeToTheSameLine() {
        let words = ["The fox.", "The fox. By Ana", "The fox. By Tom", "A The fox.", "B The fox.", "", "The fox"]
        for base in words { for a in words { for b in words {
            #expect(said(base, a, b) == said(base, b, a), "\(base) | \(a) | \(b)")
        } } }
    }

    @Test func wordsKeepTheirStyleInAMerge() {
        let base = line("The fox."), mine = [NestRun("The ", []), NestRun("fox", .bold), NestRun(".", [])], theirs = line("The fox. Yes.")
        let both = NestMerge.words(base: base, mine: mine, theirs: theirs)
        #expect(both?.map(\.text).joined() == "The fox. Yes." && both?.first { $0.style.contains(.bold) }?.text == "fox")
    }
}
