import Foundation

/// App-wide configuration values.
///
/// The server URL is resolved in this order:
/// 1. **Debug builds only:** a developer override stored in `UserDefaults`
///    (edited via `DebugSettingsView`), if it is a valid `ws://` / `wss://` URL.
/// 2. The `ServerURL` Info.plist value, injected at build time from the
///    `SERVER_URL` xcconfig setting.
/// 3. ``fallbackServerURL``, only if the Info.plist value is missing or invalid.
enum AppConfig {
    /// UserDefaults key for the Debug-only server URL override.
    static let serverURLOverrideKey = "debug.serverURLOverride"

    /// UserDefaults key for the "Use simulated ranging" debug toggle (consumed by #15).
    static let useSimulatedRangingKey = "debug.useSimulatedRanging"

    /// Info.plist key holding the build-time server URL.
    static let infoPlistServerURLKey = "ServerURL"

    /// Last-resort URL if the Info.plist value is missing or malformed.
    static let fallbackServerURL = URL(string: "ws://localhost:8080/ws")!

    /// Whether this binary was compiled with the `DEBUG` flag.
    static let isDebugBuild: Bool = {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }()

    /// Where a resolved server URL came from.
    enum ServerURLSource: Equatable, Sendable {
        case debugOverride
        case infoPlist
        case fallback
    }

    struct ServerURLResolution: Equatable, Sendable {
        let url: URL
        let source: ServerURLSource
    }

    /// The server URL the app should connect to.
    static var serverURL: URL {
        resolveServerURL().url
    }

    /// Resolves the server URL. Parameters exist so tests can exercise every branch.
    static func resolveServerURL(
        defaults: UserDefaults = .standard,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        isDebugBuild: Bool = AppConfig.isDebugBuild
    ) -> ServerURLResolution {
        if isDebugBuild,
           let override = validatedWebSocketURL(defaults.string(forKey: serverURLOverrideKey)) {
            return ServerURLResolution(url: override, source: .debugOverride)
        }
        if let plistURL = validatedWebSocketURL(infoDictionary?[infoPlistServerURLKey] as? String) {
            return ServerURLResolution(url: plistURL, source: .infoPlist)
        }
        return ServerURLResolution(url: fallbackServerURL, source: .fallback)
    }

    /// Returns a URL only if `string` is a well-formed `ws://` or `wss://` URL with a host.
    static func validatedWebSocketURL(_ string: String?) -> URL? {
        guard let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss",
              let host = components.host, !host.isEmpty,
              let url = components.url
        else {
            return nil
        }
        return url
    }

    /// Stores a Debug server URL override. Returns `false` (and stores nothing)
    /// if `string` is not a valid `ws://` / `wss://` URL.
    @discardableResult
    static func setServerURLOverride(_ string: String, defaults: UserDefaults = .standard) -> Bool {
        guard let url = validatedWebSocketURL(string) else { return false }
        defaults.set(url.absoluteString, forKey: serverURLOverrideKey)
        return true
    }

    /// Removes the Debug server URL override, reverting to the Info.plist value.
    static func clearServerURLOverride(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: serverURLOverrideKey)
    }
}
