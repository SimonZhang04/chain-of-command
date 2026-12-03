# Chain of Command — iOS app

Native Swift/SwiftUI app. iOS 17+, iPhone only, portrait, Swift 6 language mode.
Ultra Wideband (NearbyInteraction) features need a physical U1/U2-equipped iPhone.

## Opening the project

Open `ios/ChainOfCommand.xcodeproj` in **Xcode 16 or newer**.

The app (`ChainOfCommand/`) and tests (`ChainOfCommandTests/`) are **synchronized folders**:
any file you add, move or delete on disk is picked up automatically, so you never
need to edit `project.pbxproj` to add a Swift file. Put new code in the matching
skeleton folder:

```
ChainOfCommand/
  App/            app entry point, root view
  Features/Title/ Features/Lobby/ Features/Seating/
  Networking/     server connection
  Ranging/        NearbyInteraction / UWB
  Models/         game state & protocol types
  Shared/         config, utilities, shared UI
```

`ChainOfCommandTests/` mirrors this layout. Empty folders hold a `.gitkeep`, which is
excluded from the targets in the project file (otherwise Xcode would copy them all
into the bundle and fail with "Multiple commands produce …/.gitkeep"). Leave or
delete them once a folder has real files; either way works. **Don't add another
`.gitkeep`**: put a real file in a new folder instead.

Tests use Swift Testing (`import Testing`, `@Test`, `#expect`). Run them with ⌘U, or:

```sh
cd ios
xcodebuild test -project ChainOfCommand.xcodeproj -scheme ChainOfCommand \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' CODE_SIGNING_ALLOWED=NO
```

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

Debug Settings also has a **Use simulated ranging** toggle (UserDefaults key
`debug.useSimulatedRanging`). It's a placeholder for now.
