# Chain of Command — iOS app

Native Swift/SwiftUI app. iOS 17+, iPhone only, portrait, Swift 6 language mode.
Ultra Wideband (NearbyInteraction) features need a physical U1/U2-equipped iPhone.

## Layout: logic in `ChainCore`, UI in the app

The code is split so that **tests never need the Simulator or an app build**:

```
ios/
  ChainCore/                 Swift package: all platform-neutral logic, plus its tests
    Sources/ChainCore/
      Config/                server URL resolution (AppConfig)
      Models/Protocol/       wire protocol types
      Networking/            server connection
      Ranging/               ranging logic, simulated backend, NISessionProtocol
    Tests/ChainCoreTests/    Swift Testing tests, mirroring Sources/
  ChainOfCommand/            the iOS app: a thin layer of views and iOS-only glue
    App/                     entry point, root view
    Features/Title/ Features/Lobby/ Features/Seating/
    Ranging/                 NearbyInteraction adapter (LiveNISession) and service factory
    Shared/                  AppBuild, Debug Settings sheet
  Config/                    xcconfigs and Info.plist
```

**Where new code goes:** anything that doesn't need UIKit, SwiftUI or
NearbyInteraction (models, state machines, view models' logic, protocol
handling, maths) goes in `ChainCore`, with its tests. The app only holds views
and thin adapters over iOS-only frameworks. Keep those adapters too simple to
need tests, because the app target has no test target.

`ChainCore` builds for macOS as well as iOS, which is what lets its tests run
natively. Anything the app uses must be `public`.

## Running tests

Tests use Swift Testing (`import Testing`, `@Test`, `#expect`) and run on the Mac
in seconds:

```sh
swift test --package-path ios/ChainCore
```

In Xcode, open `ios/ChainCore/Package.swift` (or select the `ChainCore` scheme
with a "My Mac" destination) and press ⌘U.

To check that the app itself still compiles (no Simulator is booted):

```sh
cd ios
xcodebuild build -project ChainOfCommand.xcodeproj -scheme ChainOfCommand \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

CI (`.github/workflows/ios.yml`) runs both.

## Opening the project

Open `ios/ChainOfCommand.xcodeproj` in **Xcode 16 or newer**. It references the
`ChainCore` package locally, so edits to the package show up immediately.

The app folder (`ChainOfCommand/`) is a **synchronized folder**: any file you add,
move or delete on disk is picked up automatically, so you never need to edit
`project.pbxproj` to add a Swift file. Empty feature folders hold a `.gitkeep`,
which the project file excludes from the target (otherwise Xcode would copy them
all into the bundle and fail with "Multiple commands produce …/.gitkeep"). Leave
or delete them once a folder has real files. **Don't add another `.gitkeep`**:
put a real file in a new folder instead.

## Signing & running on a device (`Local.xcconfig`)

The shared team (`9SLN3MCR92`) and bundle ID (`com.chainofcommand.game`) are in
`Config/Base.xcconfig`; they're what TestFlight builds use. To run on your iPhone
with your own team:

```sh
cp ios/Config/Local.xcconfig.template ios/Config/Local.xcconfig
```

Then edit `Local.xcconfig`:

- `DEVELOPMENT_TEAM`: your Team ID (Xcode → Settings → Accounts).
- `APP_BUNDLE_IDENTIFIER`: a bundle ID unique to your team (needed for personal teams).

`Local.xcconfig` is gitignored and optionally included by `Debug.xcconfig` only, so it
overrides the shared defaults for Debug builds. Select your device in Xcode and press Run.
Release builds (archives) ignore it on purpose, so a TestFlight build never picks up one
developer's team, bundle ID or laptop server.

## Server URL

The app resolves the WebSocket server URL in this order (`Shared/AppConfig.swift`):

1. **Debug builds only:** an in-app override. Long-press the "Chain of Command" title
   to open **Debug Settings**, enter a `ws://` or `wss://` URL, and tap *Save Override*.
   *Reset to Default* clears it. Invalid URLs are rejected.
2. The `ServerURL` Info.plist value, set at build time from `SERVER_URL` in
   `Config/Debug.xcconfig` (default `ws://localhost:8080/ws`) or `Config/Release.xcconfig`
   (the hosted server, `wss://chain-of-command-g8pw.onrender.com/ws`).
3. A built-in `ws://localhost:8080/ws` fallback if the Info.plist value is missing or invalid.

To change the default for your own Debug builds, set `SERVER_URL` in `Local.xcconfig`.
`//` starts a comment in xcconfig files, so write URLs as:

```
SERVER_URL = ws:/$()/192.168.1.20:8080/ws
```

Notes:

- `localhost` only works in the Simulator. On a device, use your laptop's LAN IP or a
  `wss://` tunnel hostname (e.g. Cloudflare Tunnel).
- ATS allows plain `ws://` only to local-network hosts (`NSAllowsLocalNetworking`).
  Anything on the public internet must use `wss://`.
- iOS prompts for Local Network permission the first time the app reaches a LAN host.
- iOS prompts for Nearby Interaction permission when a player enters the lobby, before
  seat detection needs it. If it was denied, the lobby is blocked by
  an alert whose only button opens Settings, until the permission is turned on.

## Debug tools

Debug builds and TestFlight installs have debug tools; App Store installs don't. The app
checks for a TestFlight install at launch (`DebugTools` in `Shared/AppBuild.swift`).

- **Debug logs:** the 🐞 button in the seating screen's header. *Distances* shows what
  each pair of phones measured in the last detection attempt; *Logs* shows the app's log.
- **Debug Settings:** long-press the "Chain of Command" title. It has a **Use simulated
  ranging** toggle (UserDefaults key `debug.useSimulatedRanging`), which fakes distances
  instead of using Nearby Interaction, from the next detection attempt.
- **Debug builds only:** the server URL override in Debug Settings and the "Server: Local"
  switch on the home screen. TestFlight builds always use the hosted server.

## Invite links

The lobby's Share message includes `https://$(JOIN_LINK_HOST)/join/CODE`
(`JOIN_LINK_HOST` in `Config/Base.xcconfig`, the Render server). With the app
installed, tapping it opens the app (Associated Domains,
`Config/ChainOfCommand.entitlements`) and joins the room straight away with the
saved name; the Join sheet shows progress and any error. Without a name yet,
the code waits until they enter one and tap Join Game. In a different room, the
app asks them to leave first. If iOS opens the web page instead, its **Open in
app** button uses the app's URL scheme, `chainofcommand://join/CODE`. Parsing and behaviour live in `JoinLink` and `GameSession.handleOpenURL`.

- The server's `/.well-known/apple-app-site-association` must list this build's
  `<team>.<bundle ID>` (`APPLE_APP_IDS`, see `server/README.md`). A test checks
  the server's default matches `Base.xcconfig`.
- Free personal teams can't sign the Associated Domains entitlement: set
  `CODE_SIGN_ENTITLEMENTS =` (empty) in `Local.xcconfig`. Links then open the
  web page instead.
- Test on a device by tapping a link in Notes or Messages. Pasting it into
  Safari's address bar opens the web page; that's how iOS treats typed URLs.

## TestFlight

Release builds go to App Store Connect as **Chain of Command** (`com.chainofcommand.game`,
team `9SLN3MCR92`) and connect to the hosted server on Render.

```sh
ios/scripts/testflight.sh               # new build, same version: 0.1.0 (3) -> 0.1.0 (4)
ios/scripts/testflight.sh --minor       # minor release: 0.1.0 -> 0.1.1
ios/scripts/testflight.sh --major       # major release: 0.1.0 -> 0.2.0
ios/scripts/testflight.sh --no-upload   # build the .ipa only, to check it; changes nothing
```

Every upload raises the build number by one; `--minor` and `--major` also bump the
version. A new version needs Beta App Review before external testers get it, while more
builds of the same version usually go out without one, so only bump it for a real release. The
script needs Xcode signed in with an Apple ID on team `9SLN3MCR92` (**Xcode → Settings →
Accounts**). It builds the working tree, warns if that has uncommitted changes or isn't
`main`, runs the ChainCore tests, and asks before uploading. After a successful upload it
writes the new version and build number into `project.pbxproj` and, when run on `main`,
offers to commit and push that as "Release 0.1.0 (4)". That commit has to reach `main`, or
the next upload reuses the numbers and App Store Connect rejects it. Uploads use the *App Store Connect*
method, not *TestFlight Internal Only*, so external testers can get them.

When processing finishes (a few minutes), add the build to a group under the app's
**TestFlight** tab. External groups need Beta App Review for the first build of each version.

To do it by hand instead: in Xcode choose **Any iOS Device (arm64)**, raise
`CURRENT_PROJECT_VERSION`, then **Product → Archive** and **Distribute App → App Store
Connect**.

The app icon is a placeholder: replace
`ChainOfCommand/Assets.xcassets/AppIcon.appiconset/AppIcon.png` (1024×1024, no
transparency).
