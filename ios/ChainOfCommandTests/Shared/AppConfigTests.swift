import Foundation
import Testing
@testable import ChainOfCommand

@Suite("AppConfig server URL resolution")
struct AppConfigTests {
    private let defaults: UserDefaults
    private let plist: [String: Any] = ["ServerURL": "ws://plist.example:8080/ws"]
    private let plistURL = URL(string: "ws://plist.example:8080/ws")!

    init() {
        // Isolated suite per test instance so tests never touch .standard or each other.
        let suiteName = "AppConfigTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test("Debug override present → override wins")
    func overridePresent() {
        defaults.set("wss://override.example/ws", forKey: AppConfig.serverURLOverrideKey)

        let result = AppConfig.resolveServerURL(defaults: defaults, infoDictionary: plist, isDebugBuild: true)

        #expect(result.url == URL(string: "wss://override.example/ws")!)
        #expect(result.source == .debugOverride)
    }

    @Test("Override absent → Info.plist value")
    func overrideAbsent() {
        let result = AppConfig.resolveServerURL(defaults: defaults, infoDictionary: plist, isDebugBuild: true)

        #expect(result.url == plistURL)
        #expect(result.source == .infoPlist)
    }

    @Test(
        "Invalid override → rejected, falls back to Info.plist",
        arguments: [
            "http://override.example/ws",
            "https://override.example/ws",
            "ws://",
            "not a url",
            "",
            "   ",
        ]
    )
    func invalidOverrideFallsBack(override: String) {
        defaults.set(override, forKey: AppConfig.serverURLOverrideKey)

        let result = AppConfig.resolveServerURL(defaults: defaults, infoDictionary: plist, isDebugBuild: true)

        #expect(result.url == plistURL)
        #expect(result.source == .infoPlist)
    }

    @Test("Override ignored in Release")
    func overrideIgnoredInRelease() {
        defaults.set("wss://override.example/ws", forKey: AppConfig.serverURLOverrideKey)

        let result = AppConfig.resolveServerURL(defaults: defaults, infoDictionary: plist, isDebugBuild: false)

        #expect(result.url == plistURL)
        #expect(result.source == .infoPlist)
    }

    @Test("Missing or invalid Info.plist value → built-in fallback")
    func plistMissingOrInvalid() {
        for info: [String: Any]? in [nil, [:], ["ServerURL": "http://plist.example"], ["ServerURL": 42]] {
            let result = AppConfig.resolveServerURL(defaults: defaults, infoDictionary: info, isDebugBuild: true)
            #expect(result.url == AppConfig.fallbackServerURL)
            #expect(result.source == .fallback)
        }
    }

    @Test("Validation accepts ws/wss (any case, trimmed) and rejects everything else")
    func validation() {
        #expect(AppConfig.validatedWebSocketURL("ws://localhost:8080/ws") != nil)
        #expect(AppConfig.validatedWebSocketURL("wss://game.example.com/ws") != nil)
        #expect(AppConfig.validatedWebSocketURL("WSS://game.example.com") != nil)
        #expect(AppConfig.validatedWebSocketURL("  ws://192.168.1.20:8080/ws\n")?.absoluteString
                == "ws://192.168.1.20:8080/ws")

        #expect(AppConfig.validatedWebSocketURL(nil) == nil)
        #expect(AppConfig.validatedWebSocketURL("http://localhost:8080") == nil)
        #expect(AppConfig.validatedWebSocketURL("ftp://localhost") == nil)
        #expect(AppConfig.validatedWebSocketURL("localhost:8080") == nil)
        #expect(AppConfig.validatedWebSocketURL("ws:///path-only") == nil)
    }

    @Test("setServerURLOverride stores valid URLs and refuses invalid ones")
    func setAndClearOverride() {
        #expect(AppConfig.setServerURLOverride("http://bad.example", defaults: defaults) == false)
        #expect(defaults.string(forKey: AppConfig.serverURLOverrideKey) == nil)

        #expect(AppConfig.setServerURLOverride(" ws://10.0.0.5:8080/ws ", defaults: defaults))
        #expect(defaults.string(forKey: AppConfig.serverURLOverrideKey) == "ws://10.0.0.5:8080/ws")

        AppConfig.clearServerURLOverride(defaults: defaults)
        #expect(defaults.string(forKey: AppConfig.serverURLOverrideKey) == nil)
    }

    @Test("Built app's Info.plist carries a valid ServerURL from the xcconfig")
    func bundledInfoPlistServerURL() {
        // Tests are hosted in the app, so Bundle.main is ChainOfCommand.app.
        // Only checks validity (not the exact value) so a contributor's Local.xcconfig
        // SERVER_URL override doesn't fail the suite. Catches the xcconfig "//" comment
        // pitfall, which would truncate the value to "ws:".
        let raw = Bundle.main.object(forInfoDictionaryKey: AppConfig.infoPlistServerURLKey) as? String
        #expect(AppConfig.validatedWebSocketURL(raw) != nil, "ServerURL was \(raw ?? "nil")")
    }

    @Test("Built app's Info.plist has required privacy and ATS keys")
    func bundledInfoPlistKeys() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(info["NSNearbyInteractionUsageDescription"] as? String
                == "Chain of Command uses Ultra Wideband to detect where players are sitting.")
        #expect((info["NSLocalNetworkUsageDescription"] as? String)?.isEmpty == false)

        let ats = try #require(info["NSAppTransportSecurity"] as? [String: Any])
        #expect(ats["NSAllowsLocalNetworking"] as? Bool == true)
        #expect(ats["NSAllowsArbitraryLoads"] == nil)
    }
}
