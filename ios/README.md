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

Signing settings are not committed. To run on your iPhone:

```sh
cp ios/Config/Local.xcconfig.template ios/Config/Local.xcconfig
```

Then edit `Local.xcconfig`:

- `DEVELOPMENT_TEAM`: your Team ID (Xcode → Settings → Accounts).
- `APP_BUNDLE_IDENTIFIER`: a bundle ID unique to your team (needed for personal teams).

`Local.xcconfig` is gitignored and optionally included by `Debug.xcconfig` and
`Release.xcconfig`, so it overrides the shared defaults. Select your device in Xcode and press Run.

## Server URL

The app resolves the WebSocket server URL in this order (`Shared/AppConfig.swift`):

1. **Debug builds only:** an in-app override. Long-press the "Chain of Command" title
   to open **Debug Settings**, enter a `ws://` or `wss://` URL, and tap *Save Override*.
   *Reset to Default* clears it. Invalid URLs are rejected.
2. The `ServerURL` Info.plist value, set at build time from `SERVER_URL` in
   `Config/Debug.xcconfig` (default `ws://localhost:8080/ws`) or `Config/Release.xcconfig`.
3. A built-in `ws://localhost:8080/ws` fallback if the Info.plist value is missing or invalid.

To change the default for your own builds, set `SERVER_URL` in `Local.xcconfig`.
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

Debug Settings also has a **Use simulated ranging** toggle (UserDefaults key
`debug.useSimulatedRanging`). It's a placeholder for now.
