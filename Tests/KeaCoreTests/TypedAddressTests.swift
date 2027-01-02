import Testing
@testable import KeaCore

/// What in the search box is kept from the search engine.
struct TypedAddressTests {
    @Test(arguments: ["https://example.com", "example.com/a", "www.example.com/watch?v=abc", "example.com?key=abc", "example.com#part", "localhost:3000",
                      "localhost", "192.168.1.1", "192.168.1.1:8080/x", "example.com/reset?key=abc help", "see example.com/a"])
    func anAddress(text: String) { #expect(TypedAddress.isIn(text)) }

    @Test(arguments: ["", "you", "youtube.com", "example.com", "kea browser", "and/or", "24/7 shop", "what is 1.5", "node.js", "is it true?", "c#"])
    func words(text: String) { #expect(!TypedAddress.isIn(text)) }

    @Test func aPickedAddressStaysHomeWhileItIsChanged() {
        let picked = "example.com/reset?key=abc"
        var held = false, before = picked
        // Cut up until nothing in it reads as an address any more.
        for now in ["example.com/reset?key=ab", "examplecom/reset?key=ab", "key=ab", "key=ab and more"] {
            held = TypedAddress.isLeft(in: now, of: before, heldOne: held)
            #expect(held, "\(now)")
            before = now
        }
        // Starting over is typing words again.
        #expect(!TypedAddress.isLeft(in: "k", of: before, heldOne: held))
    }

    @Test func deletingBackToTheSiteIsWordsAgain() {
        #expect(TypedAddress.isLeft(in: "example.com/r", of: "example.com/re", heldOne: true))
        #expect(!TypedAddress.isLeft(in: "example.com", of: "example.com/", heldOne: true))
        #expect(!TypedAddress.isLeft(in: "youtube", of: "youtub", heldOne: false))
    }
}
