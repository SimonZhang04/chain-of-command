import Foundation

/// Which top-level screen the app shows. Pure function of the room snapshot,
/// so every phone shows the same screen for the same server state.
public enum Screen: Equatable, Sendable {
    case title
    case lobby
    case seating
    /// The game has started and someone is disconnected (PROTOCOL.md §7.3).
    /// The pause ends when every dropped player resumes (`resume_session`).
    case paused(missing: [PlayerInfo])
    /// A phase this app version doesn't know (Milestone 2+ server).
    case unsupportedPhase(String)

    public static func screen(for room: RoomState?) -> Screen {
        guard let room else { return .title }
        switch room.phase {
        case .lobby:
            return .lobby
        case .unknown(let raw):
            return .unsupportedPhase(raw)
        case .seating:
            let missing = room.players.filter { !$0.connected }
            return missing.isEmpty ? .seating : .paused(missing: missing)
        }
    }
}

extension RoomState {
    /// Paused: the game has started and some player is disconnected. There is
    /// no protocol field; it's derived from every snapshot (PROTOCOL.md §7.3).
    public var isPaused: Bool {
        phase != .lobby && players.contains { !$0.connected }
    }
}
