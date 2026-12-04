import Foundation

/// Room code input rules (PROTOCOL.md §6): 4 characters from an alphabet
/// without `I` and `O`, so codes can't be confused with `1` and `0`.
public enum RoomCodeRules {
    public static let length = 4
    public static let alphabet: Set<Character> = Set("ABCDEFGHJKLMNPQRSTUVWXYZ")

    /// Upper-cases, drops anything outside the alphabet (whitespace, digits,
    /// `I`, `O`, punctuation) and keeps at most 4 characters.
    public static func normalize(_ raw: String) -> String {
        String(raw.uppercased().filter(alphabet.contains).prefix(length))
    }

    /// Exactly 4 characters, all from the alphabet.
    public static func isComplete(_ code: String) -> Bool {
        code.count == length && code.allSatisfy(alphabet.contains)
    }
}
