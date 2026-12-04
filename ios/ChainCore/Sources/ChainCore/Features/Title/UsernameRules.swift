import Foundation

/// Username validation, matching the server (PROTOCOL.md §6): trimmed, 1–16
/// characters of `[A-Za-z0-9 _-]`. The server stays authoritative (for
/// example for `username_taken`); this gives instant feedback.
public enum UsernameRules {
    public static let maxLength = 16

    public enum Problem: Equatable, Sendable {
        case empty
        case tooLong
        case invalidCharacters

        public var message: String {
            switch self {
            case .empty: "Enter a name"
            case .tooLong: "Max \(UsernameRules.maxLength) characters"
            case .invalidCharacters: "Letters, numbers, spaces, _ and - only"
            }
        }
    }

    /// The name as the server will store it (leading/trailing whitespace removed).
    public static func trimmed(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `nil` if valid; otherwise the first problem, checked in this order:
    /// empty, too long, invalid characters.
    public static func problem(with raw: String) -> Problem? {
        let name = trimmed(raw)
        if name.isEmpty { return .empty }
        if name.count > maxLength { return .tooLong }
        if !name.unicodeScalars.allSatisfy(isAllowed) { return .invalidCharacters }
        return nil
    }

    public static func isValid(_ raw: String) -> Bool {
        problem(with: raw) == nil
    }

    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "A"..."Z", "a"..."z", "0"..."9", " ", "_", "-": true
        default: false
        }
    }
}
