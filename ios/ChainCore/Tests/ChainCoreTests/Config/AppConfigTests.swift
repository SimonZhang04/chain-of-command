import Foundation
import Testing
@testable import ChainCore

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

    @Test("Dev switch: Render sets the override to the hosted server, Local clears it")
    func devServerSwitch() {
        let info: [String: Any] = ["ServerURL": "ws://localhost:8080/ws", "HostedServerURL": "wss://hosted.example/ws"]
        #expect(AppConfig.devServer(defaults: defaults, infoDictionary: info) == .local)

        AppConfig.selectDevServer(.hosted, defaults: defaults, infoDictionary: info)
        #expect(AppConfig.devServer(defaults: defaults, infoDictionary: info) == .hosted)
        #expect(AppConfig.resolveServerURL(defaults: defaults, infoDictionary: info, isDebugBuild: true).url
                == URL(string: "wss://hosted.example/ws")!)
        // Release builds ignore it.
        #expect(AppConfig.resolveServerURL(defaults: defaults, infoDictionary: info, isDebugBuild: false).url
                == URL(string: "ws://localhost:8080/ws")!)

        AppConfig.selectDevServer(.local, defaults: defaults, infoDictionary: info)
        #expect(AppConfig.devServer(defaults: defaults, infoDictionary: info) == .local)
        #expect(defaults.string(forKey: AppConfig.serverURLOverrideKey) == nil)
    }

    @Test("Dev switch: a typed-in override shows as custom until replaced; no hosted URL means no Render")
    func devServerCustom() {
        let info: [String: Any] = ["HostedServerURL": "wss://hosted.example/ws"]
        AppConfig.setServerURLOverride("ws://10.0.0.5:8080/ws", defaults: defaults)
        #expect(AppConfig.devServer(defaults: defaults, infoDictionary: info) == .custom)
        AppConfig.selectDevServer(.custom, defaults: defaults, infoDictionary: info) // no-op
        #expect(defaults.string(forKey: AppConfig.serverURLOverrideKey) == "ws://10.0.0.5:8080/ws")

        AppConfig.clearServerURLOverride(defaults: defaults)
        AppConfig.selectDevServer(.hosted, defaults: defaults, infoDictionary: [:])
        #expect(AppConfig.hostedServerURL(infoDictionary: [:]) == nil)
        #expect(AppConfig.devServer(defaults: defaults, infoDictionary: [:]) == .local)
    }

    @Test("The hosted server URL is in the Info.plist and matches what Release ships")
    func hostedServerConfig() throws {
        #expect(try RepoPaths.appInfoPlist()[AppConfig.infoPlistHostedServerURLKey] as? String == "$(HOSTED_SERVER_URL)")
        let hosted = try #require(try RepoPaths.xcconfigValue("HOSTED_SERVER_URL", in: "Base.xcconfig"))
        #expect(AppConfig.validatedWebSocketURL(hosted)?.scheme == "wss")
        #expect(try RepoPaths.xcconfigValue("SERVER_URL", in: "Release.xcconfig") == hosted)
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

    // The app's configuration is checked from its source files, so no app build
    // (or Simulator) is needed.

    @Test("Info.plist takes ServerURL from the SERVER_URL build setting")
    func infoPlistServerURL() throws {
        let info = try RepoPaths.appInfoPlist()
        #expect(info[AppConfig.infoPlistServerURLKey] as? String == "$(SERVER_URL)")
    }

    @Test("Debug and Release xcconfigs define a valid SERVER_URL",
          arguments: ["Debug.xcconfig", "Release.xcconfig"])
    func xcconfigServerURL(file: String) throws {
        // Catches the xcconfig "//" comment pitfall, which truncates the value to "ws:".
        let raw = try #require(try RepoPaths.xcconfigValue("SERVER_URL", in: file))
        #expect(AppConfig.validatedWebSocketURL(raw) != nil, "SERVER_URL in \(file) was \(raw)")
        if file == "Debug.xcconfig" {
            #expect(raw == "ws://localhost:8080/ws")
        }
    }

    @Test("Release ships the hosted server over wss, and archives ignore Local.xcconfig")
    func releaseIsReproducible() throws {
        let raw = try #require(try RepoPaths.xcconfigValue("SERVER_URL", in: "Release.xcconfig"))
        let url = try #require(AppConfig.validatedWebSocketURL(raw))
        #expect(url.scheme == "wss")
        #expect(url.host() != "localhost" && url.host()?.hasSuffix(".local") == false)

        // A developer's Local.xcconfig (team, bundle ID, laptop server) must
        // never leak into a TestFlight archive.
        let release = try String(contentsOf: RepoPaths.configDirectory.appending(path: "Release.xcconfig"), encoding: .utf8)
        let includes = release.split(separator: "\n").filter { $0.hasPrefix("#include") }
        #expect(includes == [#"#include "Base.xcconfig""#])
    }

    @Test("App Store Connect settings: team, bundle ID, app icon")
    func appStoreSettings() throws {
        #expect(try RepoPaths.xcconfigValue("DEVELOPMENT_TEAM", in: "Base.xcconfig") == "9SLN3MCR92")
        #expect(try RepoPaths.xcconfigValue("APP_BUNDLE_IDENTIFIER", in: "Base.xcconfig") == "com.chainofcommand.game")
        #expect(try RepoPaths.xcconfigValue("ASSETCATALOG_COMPILER_APPICON_NAME", in: "Base.xcconfig") == "AppIcon")
        let icon = RepoPaths.iosDirectory.appending(path: "ChainOfCommand/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
        #expect(FileManager.default.fileExists(atPath: icon.path()))
    }

    @Test("Invite links: the host, the entitlement, and the server's app ID all agree")
    func inviteLinkSetup() throws {
        let host = try #require(try RepoPaths.xcconfigValue("JOIN_LINK_HOST", in: "Base.xcconfig"))
        #expect(JoinLink(host: host) != nil)
        // Links point at the server the release app talks to.
        let serverURL = try #require(try RepoPaths.xcconfigValue("SERVER_URL", in: "Release.xcconfig"))
        #expect(AppConfig.validatedWebSocketURL(serverURL)?.host() == host)

        #expect(try RepoPaths.appInfoPlist()[JoinLink.infoPlistHostKey] as? String == "$(JOIN_LINK_HOST)")
        let entitlementsPath = try #require(try RepoPaths.xcconfigValue("CODE_SIGN_ENTITLEMENTS", in: "Base.xcconfig"))
        let entitlementsData = try Data(contentsOf: RepoPaths.iosDirectory.appending(path: entitlementsPath))
        let entitlements = try #require(
            try PropertyListSerialization.propertyList(from: entitlementsData, format: nil) as? [String: Any])
        #expect(entitlements["com.apple.developer.associated-domains"] as? [String]
                == ["applinks:$(JOIN_LINK_HOST)$(APPLINKS_MODE)"])
        // Only Debug skips Apple's CDN; the TestFlight/App Store build must not.
        #expect(try RepoPaths.xcconfigValue("APPLINKS_MODE", in: "Debug.xcconfig") == "?mode=developer")
        #expect(try RepoPaths.xcconfigValue("APPLINKS_MODE", in: "Release.xcconfig") == nil)

        // The server's apple-app-site-association must name this exact app,
        // or iOS opens the links in Safari instead.
        let team = try #require(try RepoPaths.xcconfigValue("DEVELOPMENT_TEAM", in: "Base.xcconfig"))
        let bundle = try #require(try RepoPaths.xcconfigValue("APP_BUNDLE_IDENTIFIER", in: "Base.xcconfig"))
        let serverConfig = try String(
            contentsOf: RepoPaths.repoRoot.appending(path: "server/internal/config/config.go"), encoding: .utf8)
        #expect(serverConfig.contains(#"DefaultAppleAppID = "\#(team).\#(bundle)""#))
    }

    @Test("Info.plist has required privacy and ATS keys")
    func infoPlistKeys() throws {
        let info = try RepoPaths.appInfoPlist()
        #expect(info["NSNearbyInteractionUsageDescription"] as? String
                == "Chain of Command uses Ultra Wideband to detect where players are sitting.")
        #expect((info["NSLocalNetworkUsageDescription"] as? String)?.isEmpty == false)

        let ats = try #require(info["NSAppTransportSecurity"] as? [String: Any])
        #expect(ats["NSAllowsLocalNetworking"] as? Bool == true)
        #expect(ats["NSAllowsArbitraryLoads"] == nil)

        // Only standard TLS: skips App Store Connect's export-compliance question.
        #expect(info["ITSAppUsesNonExemptEncryption"] as? Bool == false)
    }
}
