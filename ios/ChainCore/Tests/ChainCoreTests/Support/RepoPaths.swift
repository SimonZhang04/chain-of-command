import Foundation

/// Locates repository files from the test sources, so tests can read the app's
/// configuration and the shared protocol fixtures without building the app.
enum RepoPaths {
    /// `ios/` — this file is `ios/ChainCore/Tests/ChainCoreTests/Support/RepoPaths.swift`.
    static let iosDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Support
        .deletingLastPathComponent() // ChainCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // ChainCore
        .deletingLastPathComponent() // ios

    static let repoRoot = iosDirectory.deletingLastPathComponent()
    static let configDirectory = iosDirectory.appending(path: "Config")

    /// The app's partial Info.plist (merged with generated keys at build time).
    static func appInfoPlist() throws -> [String: Any] {
        let data = try Data(contentsOf: configDirectory.appending(path: "ChainOfCommand-Info.plist"))
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return plist
    }

    /// The last value assigned to `key` in an xcconfig (includes aren't followed),
    /// with `//` comments stripped and `$()` expanded to nothing, as Xcode does.
    static func xcconfigValue(_ key: String, in file: String) throws -> String? {
        let text = try String(contentsOf: configDirectory.appending(path: file), encoding: .utf8)
        var value: String?
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = Substring(rawLine)
            if let comment = line.range(of: "//") { line = line[..<comment.lowerBound] }
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == key else { continue }
            value = parts[1].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$()", with: "")
        }
        return value
    }
}
