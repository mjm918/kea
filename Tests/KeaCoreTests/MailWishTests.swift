import XCTest
@testable import KeaCore

/// What a message typed to Mail's helper wants, as a model reads it, and what Kea keeps of that reading.
final class MailWishTests: XCTestCase {
    private func read(_ typed: String, _ answer: String?, _ scene: MailWishReader.Scene) -> MailWishRead? {
        MailWishReader.read(fromModel: answer, typed: typed, scene: scene)
    }

    func testAModelsAnswerIsRead() {
        XCTAssertEqual(read("anything new?", #"{"want":"catch_up","say":""}"#, .lists), MailWishRead(.catchUp))
        XCTAssertEqual(read("what did northwind say about the price", #"{"want":"all_mail","say":""}"#, .reading), MailWishRead(.allMail))
        XCTAssertEqual(read("what does she want", #"Here you go: {"want":"this_mail","say":""} "#, .reading), MailWishRead(.thisMail))
        XCTAssertEqual(read("shorter please", #"{"want":"change","say":""}"#, .writing), MailWishRead(.change))
        XCTAssertEqual(read("book a table for two", #"{"want":"other","say":""}"#, .lists), MailWishRead(.other))
        XCTAssertEqual(read("anything new?", #"{"want":"Catch Up"}"#, .lists), MailWishRead(.catchUp), "how the name is written does not matter")
    }

    func testAWishThatMakesNoSenseHereIsNoAnswer() {
        // No conversation is open: nothing to answer, nothing on screen to ask about.
        XCTAssertNil(read("tell him yes", #"{"want":"reply","say":"yes"}"#, .lists))
        XCTAssertNil(read("what does she want", #"{"want":"this_mail","say":""}"#, .lists))
        // While a mail is written, every message is about it.
        XCTAssertNil(read("book a table", #"{"want":"other","say":""}"#, .writing))
        XCTAssertNil(read("shorter", #"{"want":"change","say":""}"#, .reading))
        XCTAssertNil(read("hello", #"{"want":"greeting","say":""}"#, .reading))
        XCTAssertNil(read("hello", "I am not sure what you mean.", .reading))
        XCTAssertNil(read("hello", nil, .reading))
    }

    func testWhatIsUsualWhenNobodyCouldReadIt() {
        XCTAssertEqual(MailWishReader.Scene.lists.usual, .allMail)
        XCTAssertEqual(MailWishReader.Scene.reading.usual, .thisMail)
        XCTAssertEqual(MailWishReader.Scene.writing.usual, .change)
        for scene in [MailWishReader.Scene.lists, .reading, .writing] { XCTAssertTrue(scene.wishes.contains(scene.usual)) }
    }

    func testWhatAReplyShouldSayIsThePersonsOwnWords() {
        XCTAssertEqual(read("Draft a reply saying I can come on Friday", #"{"want":"reply","say":"I can come on Friday"}"#, .reading),
                       MailWishRead(.reply, say: "I can come on Friday"))
        XCTAssertEqual(read("draft a reply", #"{"want":"reply","say":""}"#, .reading), MailWishRead(.reply), "nothing to tell: the reply is written from the mail alone")
        // Words the model wrote by itself are not the person's: their whole message stands in.
        XCTAssertEqual(read("tell her I am ill today", #"{"want":"reply","say":"I am sorry, I am sick and cannot make it."}"#, .reading),
                       MailWishRead(.reply, say: "tell her I am ill today"))
        XCTAssertEqual(read("tell her I'm ill, today!", #"{"want":"reply","say":"i'm ill today"}"#, .reading), MailWishRead(.reply, say: "i'm ill today"),
                       "marks and capitals do not count")
        // "Say" is for a reply only.
        XCTAssertEqual(read("what does she want", #"{"want":"this_mail","say":"she wants a call"}"#, .reading), MailWishRead(.thisMail))
    }

    func testTheModelIsToldOnlyTheWishesThatMakeSense() {
        let lists = MailWishReader.instructions(.lists)
        XCTAssertTrue(lists.contains("\"catch_up\"") && lists.contains("\"all_mail\"") && lists.contains("\"other\""))
        XCTAssertFalse(lists.contains("\"reply\":") || lists.contains("\"change\":") || lists.contains("\"this_mail\":"))
        let reading = MailWishReader.instructions(.reading)
        XCTAssertTrue(reading.contains("\"reply\":") && reading.contains("\"this_mail\":"))
        XCTAssertFalse(reading.contains("\"change\":"))
        let writing = MailWishReader.instructions(.writing)
        XCTAssertTrue(writing.contains("\"change\":") && writing.contains("\"this_mail\":"))
        XCTAssertFalse(writing.contains("\"reply\":") || writing.contains("\"other\":"))
        XCTAssertEqual(MailWishReader.prompt("anything new?"), "Message: anything new?")
    }
}
