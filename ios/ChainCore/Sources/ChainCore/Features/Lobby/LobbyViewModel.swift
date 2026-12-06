import Foundation
import Observation

/// Everything the Lobby screen shows, derived from the session's snapshot
/// (#14). Player limits always come from the snapshot, never constants.
@MainActor
@Observable
public final class LobbyViewModel {
    public struct PlayerRow: Identifiable, Equatable, Sendable {
        public let id: String
        public let username: String
        public let isHost: Bool
        public let isYou: Bool
    }

    @ObservationIgnored private let session: GameSession

    public init(session: GameSession) {
        self.session = session
    }

    private var room: RoomState? { session.room }

    // MARK: Room

    public var code: String { room?.code ?? "" }
    /// What Share sends: the code, plus an invite link that opens the app
    /// straight to the Join sheet (when links are configured).
    public var shareMessage: String {
        let text = "Join my Chain of Command game: \(code)"
        guard let link = session.joinLink, !code.isEmpty else { return text }
        return "\(text)\n\(link.url(for: code).absoluteString)"
    }

    /// Players in join order (the server's order).
    public var players: [PlayerRow] {
        (room?.players ?? []).map {
            PlayerRow(id: $0.id, username: $0.username, isHost: $0.id == room?.hostPlayerId, isYou: $0.id == session.localPlayerId)
        }
    }

    /// "n / maxPlayers".
    public var countText: String { "\(players.count) / \(room?.maxPlayers ?? 0)" }

    // MARK: Start

    /// Only the host sees Start; everyone else sees ``waitingText``.
    /// Re-derived from every snapshot, since the host can change in the lobby.
    public var showsStartButton: Bool { session.isHost }
    public let waitingText = "Waiting for the host to start…"

    public var hasEnoughPlayers: Bool {
        guard let room else { return false }
        return room.players.count >= room.minPlayers
    }

    public var isStarting: Bool { session.pendingRequest == .startGame }
    public var canStart: Bool { session.isHost && hasEnoughPlayers && !isStarting }

    /// "Need at least {minPlayers} players", shown to the host while short.
    public var startHint: String? {
        guard session.isHost, let room, !hasEnoughPlayers else { return nil }
        return "Need at least \(room.minPlayers) players"
    }

    public func startGame() async {
        guard canStart else { return }
        await session.startGame()
    }

    // MARK: Leave

    /// The confirmation shown before leaving. In the lobby the host role
    /// passes to the earliest-joined remaining player (PROTOCOL.md §7.3).
    public var leaveConfirmationMessage: String { session.leaveConfirmationMessage }

    public func leave() async {
        await session.leave()
    }
}
