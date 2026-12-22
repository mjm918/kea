import XCTest
@testable import KeaCore

final class IMAPNamesAndSetsTests: XCTestCase {
    // MARK: - Modified UTF-7

    func testDecodesWellKnownNames() {
        XCTAssertEqual(IMAPUTF7.decode("Entw&APw-rfe"), "Entwürfe")
        XCTAssertEqual(IMAPUTF7.decode("&AMk-l&AOk-ments envoy&AOk-s"), "Éléments envoyés")
        XCTAssertEqual(IMAPUTF7.decode("&ZeVnLIqe-"), "日本語")
        XCTAssertEqual(IMAPUTF7.decode("~peter/mail/&U,BTFw-/&ZeVnLIqe-"), "~peter/mail/台北/日本語")
        XCTAssertEqual(IMAPUTF7.decode("&BB4EQgQ,BEAEMAQyBDsENQQ9BD0ESwQ1-"), "Отправленные")
        XCTAssertEqual(IMAPUTF7.decode("Tom &- Jerry"), "Tom & Jerry")
        XCTAssertEqual(IMAPUTF7.decode("INBOX"), "INBOX")
        XCTAssertEqual(IMAPUTF7.decode(""), "")
    }

    func testEncodes() {
        XCTAssertEqual(IMAPUTF7.encode("Entwürfe"), "Entw&APw-rfe")
        XCTAssertEqual(IMAPUTF7.encode("日本語"), "&ZeVnLIqe-")
        XCTAssertEqual(IMAPUTF7.encode("~peter/mail/台北/日本語"), "~peter/mail/&U,BTFw-/&ZeVnLIqe-")
        XCTAssertEqual(IMAPUTF7.encode("Tom & Jerry"), "Tom &- Jerry")
        XCTAssertEqual(IMAPUTF7.encode("Sent Items"), "Sent Items")
    }

    func testRoundTripsHardNames() {
        for name in ["Reisen 🏝️ 2026", "a&b&&c", "Größe/Maße", "ملفات", "tab\there", "&", "-&-", "x😀y😀", "Привет, мир"] {
            let wire = IMAPUTF7.encode(name)
            XCTAssertTrue(wire.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0x7F }, wire)
            XCTAssertEqual(IMAPUTF7.decode(wire), name, wire)
        }
    }

    func testMalformedNamesGiveNil() {
        XCTAssertNil(IMAPUTF7.decode("broken &APw"))      // never closed
        XCTAssertNil(IMAPUTF7.decode("&!!!-"))            // not base64
        XCTAssertNil(IMAPUTF7.decode("&AA-"))             // half a letter
        XCTAssertNil(IMAPUTF7.decode("&AAA=-"))           // padding is not allowed
        XCTAssertNil(IMAPUTF7.decode("Entwürfe"))         // not ASCII at all
    }

    func testReadableKeepsPlainUTF8AndOddNames() {
        XCTAssertEqual(IMAPUTF7.readable("Entw&APw-rfe"), "Entwürfe")
        XCTAssertEqual(IMAPUTF7.readable("Entwürfe"), "Entwürfe")
        XCTAssertEqual(IMAPUTF7.readable("R&D"), "R&D")
        XCTAssertEqual(IMAPUTF7.readable("Sent"), "Sent")
    }

    // MARK: - Sets

    func testSetIsBuiltCompactly() {
        XCTAssertEqual(IMAPSet([1, 2, 3, 7]).text, "1:3,7")
        XCTAssertEqual(IMAPSet([9, 3, 1, 2, 2, 10, 20]).text, "1:3,9:10,20")
        XCTAssertEqual(IMAPSet([5]).text, "5")
        XCTAssertEqual(IMAPSet([0, 4]).text, "4")
        XCTAssertEqual(IMAPSet([UInt32.max - 1, UInt32.max]).text, "4294967294:4294967295")
        XCTAssertTrue(IMAPSet([]).isEmpty)
        XCTAssertTrue(IMAPSet([0]).isEmpty)
    }

    func testOtherWaysToMakeASet() {
        XCTAssertEqual(IMAPSet(uid: 12).text, "12")
        XCTAssertEqual(IMAPSet(4...9).text, "4:9")
        XCTAssertEqual(IMAPSet(4...4).text, "4")
        XCTAssertEqual(IMAPSet(0...3).text, "1:3")
        XCTAssertEqual(IMAPSet.from(120).text, "120:*")
        XCTAssertEqual(IMAPSet.from(0).text, "1:*")
        XCTAssertEqual(IMAPSet.all.text, "1:*")
        XCTAssertEqual(IMAPSet.all.description, "1:*")
    }

    func testHandWrittenSetsAreChecked() {
        XCTAssertEqual(IMAPSet(text: "1:5,9,12:*")?.text, "1:5,9,12:*")
        XCTAssertEqual(IMAPSet(text: "*")?.text, "*")
        for bad in ["", "1,,2", "a", "1:2:3", "0", "1 2", "1:", "1\r\nLOGOUT", "-1", "+5"] {
            XCTAssertNil(IMAPSet(text: bad), bad)
        }
    }

    func testReadingASetBack() {
        XCTAssertEqual(IMAPSet.uids(in: "304,319:320"), [304, 319, 320])
        XCTAssertEqual(IMAPSet.uids(in: "3956:3958"), [3956, 3957, 3958])
        XCTAssertEqual(IMAPSet.uids(in: "5:3"), [5, 4, 3])
        XCTAssertNil(IMAPSet.uids(in: "1:*"))
        XCTAssertNil(IMAPSet.uids(in: "1:4294967295"))
        XCTAssertNil(IMAPSet.uids(in: "x"))
        XCTAssertNil(IMAPSet.uids(in: "0"))
    }

    func testLongListsAreCutIntoBatches() {
        let uids = stride(from: UInt32(1), through: 4001, by: 2).map { $0 }
        let batches = IMAPSet.batches(uids, longest: 200)
        XCTAssertGreaterThan(batches.count, 10)
        XCTAssertTrue(batches.allSatisfy { $0.text.count <= 200 && !$0.isEmpty })
        XCTAssertEqual(batches.flatMap { IMAPSet.uids(in: $0.text) ?? [] }, uids)
        XCTAssertEqual(IMAPSet.batches([1, 2, 3]).map(\.text), ["1:3"])
        XCTAssertTrue(IMAPSet.batches([]).isEmpty)
    }

    // MARK: - What a mailbox is for

    private func box(_ name: String, _ attributes: [String] = [], delimiter: String? = "/") -> IMAPMailbox {
        IMAPMailbox(name: name, rawName: name, delimiter: delimiter, attributes: attributes, role: .none)
    }

    private func roles(_ boxes: [IMAPMailbox]) -> [String: IMAPRole] {
        Dictionary(uniqueKeysWithValues: IMAPRoles.assign(boxes).map { ($0.name, $0.role) })
    }

    func testMarksGiveTheRole() {
        let found = roles([
            box("INBOX"), box("Postausgang", ["\\HasNoChildren", "\\Sent"]), box("A", ["\\Drafts"]), box("B", ["\\TRASH"]),
            box("C", ["\\Junk"]), box("D", ["\\Archive"]), box("E", ["\\All"]), box("F", ["\\Flagged"]), box("G", ["\\Important"]),
        ])
        XCTAssertEqual(found, ["INBOX": .inbox, "Postausgang": .sent, "A": .drafts, "B": .trash, "C": .junk,
                               "D": .archive, "E": .all, "F": .flagged, "G": .none])
    }

    func testOlderGmailMarks() {
        let found = roles([box("Posteingang", ["\\Inbox"]), box("X", ["\\AllMail"]), box("Y", ["\\Spam"]), box("Z", ["\\Starred"])])
        XCTAssertEqual(found, ["Posteingang": .inbox, "X": .all, "Y": .junk, "Z": .flagged])
    }

    func testNamesAreOnlyAGuessForRolesNoMarkClaimed() {
        let found = roles([
            box("INBOX"), box("Sent"), box("Gesendet", ["\\Sent"]), box("Drafts"), box("Trash"), box("Spam"), box("Archive"),
        ])
        XCTAssertEqual(found["Gesendet"], .sent)
        XCTAssertEqual(found["Sent"], IMAPRole.none)      // the mark already named the sent mailbox
        XCTAssertEqual(found["Drafts"], .drafts)
        XCTAssertEqual(found["Trash"], .trash)
        XCTAssertEqual(found["Spam"], .junk)
        XCTAssertEqual(found["Archive"], .archive)
    }

    func testGuessIsCarefulAboutDepth() {
        let found = roles([
            box("inbox"), box("Work/Sent"), box("INBOX/Sent Items"), box("Clients/Acme/Trash"), box("[Gmail]/Papierkorb"),
            box("Drafts/Old"), box("Notes"),
        ])
        XCTAssertEqual(found["inbox"], .inbox)
        XCTAssertEqual(found["Work/Sent"], IMAPRole.none)
        XCTAssertEqual(found["INBOX/Sent Items"], .sent)
        XCTAssertEqual(found["Clients/Acme/Trash"], IMAPRole.none)
        XCTAssertEqual(found["[Gmail]/Papierkorb"], .trash)
        XCTAssertEqual(found["Drafts/Old"], IMAPRole.none)
        XCTAssertEqual(found["Notes"], IMAPRole.none)
    }

    func testGuessPrefersTheTopLevelAndTheUsualName() {
        let found = roles([box("INBOX"), box("INBOX/Trash"), box("Deleted Items"), box("Trash")])
        XCTAssertEqual(found["Trash"], .trash)
        XCTAssertEqual(found["Deleted Items"], IMAPRole.none)
        XCTAssertEqual(found["INBOX/Trash"], IMAPRole.none)
    }

    func testGuessKnowsAFewLanguages() {
        let found = roles([
            box("INBOX.Gesendete Elemente", delimiter: "."), box("INBOX.Brouillons", delimiter: "."),
            box("INBOX.Papelera", delimiter: "."), box("INBOX.迷惑メール", delimiter: "."), box("INBOX.Архив", delimiter: "."),
        ])
        XCTAssertEqual(found["INBOX.Gesendete Elemente"], .sent)
        XCTAssertEqual(found["INBOX.Brouillons"], .drafts)
        XCTAssertEqual(found["INBOX.Papelera"], .trash)
        XCTAssertEqual(found["INBOX.迷惑メール"], .junk)
        XCTAssertEqual(found["INBOX.Архив"], .archive)
    }

    func testTwoMailboxesWithOneMarkKeepOnlyTheFirst() {
        let found = IMAPRoles.assign([box("One", ["\\Sent"]), box("Two", ["\\Sent"])])
        XCTAssertEqual(found.map(\.role), [.sent, .none])
    }
}
