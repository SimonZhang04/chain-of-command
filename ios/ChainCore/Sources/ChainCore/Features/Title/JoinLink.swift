import Foundation

/// Invite links shared from the lobby: `https://<host>/join/<CODE>`.
///
/// With the app installed, iOS opens them in the app (a universal link: the
/// server's apple-app-site-association file lists this app for `/join/*`,
/// and the app's Associated Domains entitlement names the host). Otherwise
/// the server shows a page whose "Open in app" button uses the app's own
/// URL scheme, `chainofcommand://join/<CODE>`, which this also accepts.
public struct JoinLink: Equatable, Sendable {
    /// Info.plist key holding the link host, from the `JOIN_LINK_HOST`
    /// build setting.
    public static let infoPlistHostKey = "JoinLinkHost"
    public static let pathPrefix = "join"
    /// The app's URL scheme (CFBundleURLTypes), for the web page's button.
    public static let appScheme = "chainofcommand"

    /// The domain links point at, e.g. `chain-of-command-g8pw.onrender.com`.
    public let host: String

    /// `nil` for an empty or malformed host (then links aren't offered).
    public init?(host: String?) {
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty, !host.contains("/"), !host.contains(":"), !host.contains("$"),
              URL(string: "https://\(host)")?.host() == host
        else { return nil }
        self.host = host
    }

    /// Reads the host from the app's Info.plist.
    public init?(infoDictionary: [String: Any]?) {
        self.init(host: infoDictionary?[Self.infoPlistHostKey] as? String)
    }

    /// The invite link for a room.
    public func url(for code: String) -> URL {
        URL(string: "https://\(host)/\(Self.pathPrefix)/\(code)")!
    }

    /// The room code in an invite link, or `nil` if `url` isn't one (another
    /// host, another path, or not a valid code).
    public func code(from url: URL) -> String? {
        let parts = url.pathComponents.filter { $0 != "/" }
        let raw: String
        switch url.scheme?.lowercased() {
        case "https":
            guard url.host()?.lowercased() == host, parts.count == 2, parts[0] == Self.pathPrefix else { return nil }
            raw = parts[1]
        case Self.appScheme:
            // chainofcommand://join/CODE: "join" is the URL's host.
            guard url.host()?.lowercased() == Self.pathPrefix, parts.count == 1 else { return nil }
            raw = parts[0]
        default:
            return nil
        }
        let code = RoomCodeRules.normalize(raw)
        // normalize() drops characters outside the alphabet; a link with any
        // of those isn't a code we should guess at.
        guard code.count == raw.count, RoomCodeRules.isComplete(code) else { return nil }
        return code
    }
}
