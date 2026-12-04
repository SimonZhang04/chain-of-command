import Foundation

/// An error to show the player, already worded for them.
public struct UserFacingError: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let message: String
    /// The server error code, when the error came from an `error` message.
    public let code: ProtocolErrorCode?
    /// The request that caused it, when known (lets screens show it inline).
    public let request: GameSession.RequestKind?

    public init(message: String, code: ProtocolErrorCode? = nil, request: GameSession.RequestKind? = nil) {
        self.message = message
        self.code = code
        self.request = request
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.code == rhs.code && lhs.request == rhs.request
    }

    // MARK: Messages

    public static let genericMessage = "Something went wrong. Please try again."
    public static let connectionLostMessage = "Lost connection to the server."
    public static let cannotConnectMessage = "Couldn't reach the game server. Check your connection and try again."

    /// A friendly message for every protocol error code (PROTOCOL.md §5), with
    /// a generic fallback for codes this app version doesn't know.
    public static func message(for code: ProtocolErrorCode) -> String {
        switch code {
        case .invalidMessage: "The app sent something the server didn't understand. Please try again."
        case .unsupportedProtocolVersion: "This version of the app is out of date. Please update it."
        case .invalidUsername: "Names can be 1–16 letters, numbers, spaces, _ or -."
        case .usernameTaken: "Someone in that room already uses this name."
        case .roomNotFound: "No room with that code."
        case .roomFull: "That room is full."
        case .gameInProgress: "That game has already started."
        case .alreadyInRoom: "You're already in a room."
        case .notInRoom: "You're not in a room any more."
        case .notHost: "Only the host can do that."
        case .notEnoughPlayers: "Not enough players to start yet."
        case .invalidPhase: "You can't do that right now."
        case .detectionInProgress: "Seat detection is still running."
        case .staleAttempt: "That seat detection attempt has already ended."
        case .unknownPlayer: "That player isn't in the room."
        case .sessionNotFound: "You were away too long and lost your place in the room."
        case .unknown: genericMessage
        }
    }

    /// Why a room closed (PROTOCOL.md §9.3).
    public static func message(for reason: RoomClosedReason) -> String {
        switch reason {
        case .hostLeft: "The host closed the room."
        case .serverShutdown: "The game server shut down."
        case .unknown: "The room was closed."
        }
    }
}
