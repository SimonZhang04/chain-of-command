import Foundation

extension GameSession {
    /// Canned states for SwiftUI previews.
    public enum PreviewState: Sendable {
        case title, lobby, seating, paused, unsupportedPhase
    }

    /// A session in a canned state, backed by a connection that does nothing.
    /// `detection` sets the seating detection state (seating states only);
    /// `longNames` uses 16-character usernames, the maximum.
    public static func preview(
        _ state: PreviewState,
        asHost: Bool = true,
        playerCount: Int = 4,
        detection: DetectionState? = nil,
        longNames: Bool = false,
        recentRoomCodes: [String] = []
    ) -> GameSession {
        var recentRooms: RecentRoomsStore?
        if !recentRoomCodes.isEmpty, let defaults = UserDefaults(suiteName: "preview.recentRooms") {
            defaults.removePersistentDomain(forName: "preview.recentRooms")
            let store = RecentRoomsStore(defaults: defaults)
            for code in recentRoomCodes.reversed() {
                store.record(code: code, username: "Alice", sessionToken: "preview")
            }
            recentRooms = store
        }
        let session = GameSession(makeConnection: { PreviewConnection() }, serverURL: { URL(string: "ws://preview.invalid/ws")! },
                                  recentRooms: recentRooms)
        guard state != .title else { return session }

        let names = longNames
            ? (0..<16).map { "Wellington-\(String(format: "%05d", $0 + 1))" } // 16 characters
            : ["Alice", "Bob", "Carol", "Dave", "Erin", "Frank", "Grace", "Heidi", "Ivan", "Judy",
               "Ken", "Liam", "Mia", "Noah", "Olga", "Pat"]
        var players = (0..<max(1, min(playerCount, names.count))).map { i in
            PlayerInfo(id: "player-\(i)", username: names[i], isHost: i == 0, connected: true)
        }
        let phase: Phase
        switch state {
        case .title, .lobby: phase = .lobby
        case .seating: phase = .seating
        case .paused:
            phase = .seating
            if players.count > 1 { players[players.count - 1].connected = false }
        case .unsupportedPhase: phase = .unknown("role_reveal")
        }
        let room = RoomState(
            code: "KXQT", version: 1, phase: phase, hostPlayerId: players[0].id,
            minPlayers: 2, maxPlayers: 10, players: players,
            seating: phase == .lobby ? nil : SeatingState(
                order: players.map(\.id), readyPlayerIds: Array(players.prefix(players.count / 2).map(\.id)),
                detection: detection ?? DetectionState(status: .pending, attemptId: 0, windowMs: 2000)))
        let me = asHost ? players[0].id : players[min(1, players.count - 1)].id
        session.handle(.roomJoined(.init(playerId: me, sessionToken: "preview", room: room)))
        return session
    }
}

/// A `ServerConnection` that never connects anywhere; for previews only.
@MainActor
private final class PreviewConnection: ServerConnection {
    let messages = AsyncStream<ServerMessage> { _ in }
    let state = AsyncStream<ConnectionState> { _ in }
    func connect(to url: URL) async throws {}
    func send(_ message: ClientMessage, requestId: String?) async throws {}
    func disconnect() {}
}
