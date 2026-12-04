import Testing
@testable import ChainCore

@Suite("UsernameRules")
struct UsernameRulesTests {
    @Test("Accepts boundary cases", arguments: ["A", "Abcdefghijklmnop", "Mr Smith", "a_b-c 9", "  Bob  "])
    func accepts(name: String) {
        #expect(UsernameRules.isValid(name))
    }

    @Test("Rejects with the right message")
    func rejects() {
        #expect(UsernameRules.problem(with: "") == .empty)
        #expect(UsernameRules.problem(with: "   \n") == .empty)
        #expect(UsernameRules.problem(with: "Abcdefghijklmnopq") == .tooLong) // 17
        #expect(UsernameRules.problem(with: "Bob😀") == .invalidCharacters)
        #expect(UsernameRules.problem(with: "Bob!") == .invalidCharacters)
        #expect(UsernameRules.problem(with: "Zoë") == .invalidCharacters)
        #expect(UsernameRules.problem(with: "a\tb") == .invalidCharacters)
    }

    @Test("Messages match the spec")
    func messages() {
        #expect(UsernameRules.Problem.empty.message == "Enter a name")
        #expect(UsernameRules.Problem.tooLong.message == "Max 16 characters")
        #expect(UsernameRules.Problem.invalidCharacters.message == "Letters, numbers, spaces, _ and - only")
    }

    @Test("Trims surrounding whitespace only")
    func trims() {
        #expect(UsernameRules.trimmed("  Mr Smith \n") == "Mr Smith")
    }
}

@Suite("RoomCodeRules")
struct RoomCodeRulesTests {
    @Test("normalize upper-cases, strips whitespace, I, O and digits, and truncates at 4")
    func normalize() {
        #expect(RoomCodeRules.normalize("ab c") == "ABC")
        #expect(RoomCodeRules.normalize("kIxO1q0t") == "KXQT")
        #expect(RoomCodeRules.normalize("abcdefg") == "ABCD")
        #expect(RoomCodeRules.normalize(" k-x.q t ") == "KXQT")
        #expect(RoomCodeRules.normalize("") == "")
    }

    @Test("isComplete needs exactly 4 alphabet characters")
    func complete() {
        #expect(RoomCodeRules.isComplete("KXQT"))
        #expect(!RoomCodeRules.isComplete("KXQ"))
        #expect(!RoomCodeRules.isComplete("KXQI"))
        #expect(!RoomCodeRules.isComplete("KXQTA"))
    }
}
