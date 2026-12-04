# Chain of Command

Chain of Command is a social deduction game built into a iOS application, with a server component. This monorepo contains source code for both.

# Background on Game and Rules

See the Manual (Chain_of_Command_Manual_v1.pdf) and Role Book (Chain_of_Command_Role_Book_v1.pdf) for details on the game and its rules.

# iOS Application

The application is built natively for iOS using Swift and SwiftUI. It is designed for modern iPhones with 5G capability (containing Ultra Wideband capability), especially exploiting the [NearbyInteraction Framework](https://developer.apple.com/documentation/nearbyinteraction) to detect the relative positions of players in a game. The application is designed to be used in a social setting, with players sitting around a table and also in a free-roam setting.

# Server Component

The server is implemented in Go (Gin for HTTP, WebSocket for real-time messaging) and is the authoritative game server: clients send intents, the server validates them and broadcasts full `room_state` snapshots to every player in a room. Each room runs as a single-goroutine actor owning all room state, and all state lives in memory (no persistence yet).

The wire contract is shared by the server and iOS app and lives in `protocol/PROTOCOL.md`, with one JSON fixture per message in `protocol/fixtures/` used as a contract test by both the Go and Swift test suites. The server can be run locally with `docker-compose.yml`. See `docs/architecture.md` for the full architecture and `Milestones.md` for current scope.
