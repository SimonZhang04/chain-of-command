import Foundation

/// App-wide configuration values.
///
/// The server URL is resolved in this order:
/// 1. **Debug builds only:** a developer override stored in `UserDefaults`
///    (edited via `DebugSettingsView`), if it is a valid `ws://` / `wss://` URL.
/// 2. The `ServerURL` Info.plist value, injected at build time from the
///    `SERVER_URL` xcconfig setting.
/// 3. ``fallbackServerURL``, only if the Info.plist value is missing or invalid.
///
/// Whether this is a Debug build is always passed in by the app (`AppBuild.isDebug`)
/// rather than decided here, so the Release rule can't depend on how Xcode
/// happens to compile this package.
public enum AppConfig {
    /// UserDefaults key for the Debug-only server URL override.
    public static let serverURLOverrideKey = "debug.serverURLOverride"

    /// UserDefaults key for the "Use simulated ranging" debug toggle (consumed by #15).
    public static let useSimulatedRangingKey = "debug.useSimulatedRanging"

    /// Info.plist key holding the build-time server URL.
    public static let infoPlistServerURLKey = "ServerURL"

    /// Last-resort URL if the Info.plist value is missing or malformed.
    public static let fallbackServerURL = URL(string: "ws://localhost:8080/ws")!

    /// Where a resolved server URL came from.
    public enum ServerURLSource: Equatable, Sendable {
        case debugOverride
        case infoPlist
        case fallback
    }

    public struct ServerURLResolution: Equatable, Sendable {
        public let url: URL
        public let source: ServerURLSource
    }

    /// Resolves the server URL. `isDebugBuild` gates the UserDefaults override.
    public static func resolveServerURL(
        defaults: UserDefaults = .standard,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        isDebugBuild: Bool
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
    public static func validatedWebSocketURL(_ string: String?) -> URL? {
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
    public static func setServerURLOverride(_ string: String, defaults: UserDefaults = .standard) -> Bool {
        guard let url = validatedWebSocketURL(string) else { return false }
        defaults.set(url.absoluteString, forKey: serverURLOverrideKey)
        return true
    }

    /// Removes the Debug server URL override, reverting to the Info.plist value.
    public static func clearServerURLOverride(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: serverURLOverrideKey)
    }

    // MARK: Dev server switch (Debug builds)

    /// Info.plist key holding the hosted (Render) server URL, from the
    /// `HOSTED_SERVER_URL` build setting. Present in every build so Debug
    /// builds can switch to it.
    public static let infoPlistHostedServerURLKey = "HostedServerURL"

    /// The hosted server, if the build has a valid one.
    public static func hostedServerURL(infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> URL? {
        validatedWebSocketURL(infoDictionary?[infoPlistHostedServerURLKey] as? String)
    }

    /// Which server a Debug build uses, for the home screen's dev switch.
    public enum DevServer: Equatable, Sendable {
        /// The build's own default (`SERVER_URL`: this Mac for Debug builds).
        case local
        /// The hosted server (Render).
        case hosted
        /// Some other override, typed in Debug Settings.
        case custom
    }

    public static func devServer(
        defaults: UserDefaults = .standard,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary
    ) -> DevServer {
        guard let override = validatedWebSocketURL(defaults.string(forKey: serverURLOverrideKey)) else { return .local }
        return override == hostedServerURL(infoDictionary: infoDictionary) ? .hosted : .custom
    }

    /// Switches a Debug build to the local or hosted server (by setting or
    /// clearing the override). `.custom` does nothing: set it in Debug Settings.
    public static func selectDevServer(
        _ server: DevServer,
        defaults: UserDefaults = .standard,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary
    ) {
        switch server {
        case .local:
            clearServerURLOverride(defaults: defaults)
        case .hosted:
            if let hosted = hostedServerURL(infoDictionary: infoDictionary) {
                defaults.set(hosted.absoluteString, forKey: serverURLOverrideKey)
            }
        case .custom:
            break
        }
    }
}
