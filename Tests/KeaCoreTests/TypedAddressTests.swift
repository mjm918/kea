import Testing
@testable import KeaCore

/// What in the search box is kept from the search engine.
struct TypedAddressTests {
    @Test(arguments: ["https://example.com", "example.com/a", "www.example.com/watch?v=abc", "example.com?key=abc", "example.com#part", "localhost:3000",
                      "localhost", "192.168.1.1", "192.168.1.1:8080/x", "example.com/reset?key=abc help", "see example.com/a"])
    func anAddress(text: String) { #expect(TypedAddress.isIn(text)) }

    @Test(arguments: ["", "you", "youtube.com", "example.com", "kea browser", "and/or", "24/7 shop", "what is 1.5", "node.js", "is it true?", "c#"])
    func words(text: String) { #expect(!TypedAddress.isIn(text)) }

    /// Is it held after the box showed all of these, one after the other?
    private func held(_ shown: String...) -> [Bool] {
        var address = TypedAddress()
        return zip(shown, shown.dropFirst()).map { address.change(from: $0, to: $1); return address.held }
    }

    @Test func aPickedAddressStaysHomeWhileItIsCutUp() {
        #expect(held("example.com/reset?key=abc", "example.com/reset?key=ab", "examplecom/reset?key=ab", "key=ab", "key=a", "key=", "key", "key and more") == Array(repeating: true, count: 7))
        #expect(held("https://example.com/a?key=abc", "ttps//examplecom/a?key=abc", "abc", "ab") == [true, true, true])
        #expect(held("see example.com/a?key=abc", "see", "key") == [true, true])
    }

    @Test func aNameOfYourOwnStaysHomeToo() {
        var address = TypedAddress()
        address.keep("Garden")
        address.change(from: "Garden", to: "Garde")
        #expect(address.held)
        address.change(from: "Garde", to: "")
        address.change(from: "", to: "tulips")
        #expect(!address.held)
    }

    @Test func aPickedSuggestionIsWords() {
        var address = TypedAddress()
        address.change(from: "example.com/a?key=abc", to: "example.com/a?key=ab")
        address.change(from: "garden birds", to: "garden bird")
        #expect(!address.held)
    }

    @Test func startingOverIsWordsAgain() {
        #expect(held("example.com/reset?key=abc", "k", "ke", "kea") == [false, false, false])
        #expect(held("example.com/reset?key=abc", "", "kea") == [false, false])
        #expect(held("", "y", "yo", "you", "youtube.com", "youtube.com/w", "youtube.com/wa", "") == [false, false, false, false, true, true, false])
    }

    @Test func undoBringsItBackHeld() {
        #expect(held("example.com/reset?key=abc", "key=abc", "", "key=abc") == [true, false, true])
        // After longer words, and to a piece that was cut up before.
        #expect(held("example.com/reset?key=abc", "key=abc", "key=ab", "", "garden birds", "key=ab", "key=abc") == [true, true, false, false, true, true])
        // Typed letter by letter.
        #expect(held("example.com/", "example.com/k", "example.com/ke", "example.com/key", "", "key") == [true, true, true, false, true])
    }

    @Test func aPieceOfItPastedIsHeld() {
        #expect(held("example.com/reset?key=abc", "", "my ", "my key=abc") == [false, false, true])
        #expect(held("example.com/reset?key=abc", "", "garden birds") == [false, false])
        // One address over another: pieces of both are known.
        #expect(held("example.com/reset?key=abc", "other.example/x?code=77", "", "code=77") == [true, false, true])
        #expect(held("example.com/reset?key=abc", "other.example/x?code=77", "", "key=abc") == [true, false, true])
    }
}
