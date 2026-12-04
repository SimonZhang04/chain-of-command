import Foundation

/// The wire protocol version this app speaks (PROTOCOL.md).
public enum GameProtocol {
    public static let protocolVersion = 1
}

/// A string enum that must tolerate values it doesn't know (PROTOCOL.md §3).
/// Unknown values decode to an `.unknown(raw)` case and re-encode unchanged.
public protocol OpenEnum: Codable, Hashable, Sendable {
    init(rawValue: String)
    var rawValue: String { get }
}

extension OpenEnum {
    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// `RoomState.phase`. Milestone 2 adds phases; older clients show a placeholder.
public enum Phase: OpenEnum {
    case lobby
    case seating
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "lobby": self = .lobby
        case "seating": self = .seating
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .lobby: "lobby"
        case .seating: "seating"
        case .unknown(let raw): raw
        }
    }
}

/// `DetectionState.status`.
public enum DetectionStatus: OpenEnum {
    case pending
    case detecting
    case complete
    case failed
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "pending": self = .pending
        case "detecting": self = .detecting
        case "complete": self = .complete
        case "failed": self = .failed
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .pending: "pending"
        case .detecting: "detecting"
        case .complete: "complete"
        case .failed: "failed"
        case .unknown(let raw): raw
        }
    }
}

/// `DetectionState.failureReason`.
public enum DetectionFailureReason: OpenEnum {
    case insufficientData
    case solverError
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "insufficient_data": self = .insufficientData
        case "solver_error": self = .solverError
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .insufficientData: "insufficient_data"
        case .solverError: "solver_error"
        case .unknown(let raw): raw
        }
    }
}

/// `room_closed.reason`.
public enum RoomClosedReason: OpenEnum {
    case hostLeft
    case serverShutdown
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "host_left": self = .hostLeft
        case "server_shutdown": self = .serverShutdown
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .hostLeft: "host_left"
        case .serverShutdown: "server_shutdown"
        case .unknown(let raw): raw
        }
    }
}

/// `error.code` (PROTOCOL.md §5). Unknown codes decode to `.unknown`; show `message`.
public enum ProtocolErrorCode: OpenEnum {
    case invalidMessage
    case unsupportedProtocolVersion
    case invalidUsername
    case usernameTaken
    case roomNotFound
    case roomFull
    case gameInProgress
    case alreadyInRoom
    case notInRoom
    case notHost
    case notEnoughPlayers
    case invalidPhase
    case detectionInProgress
    case staleAttempt
    case unknownPlayer
    case sessionNotFound
    case unknown(String)

    private static let known: [(Self, String)] = [
        (.invalidMessage, "invalid_message"),
        (.unsupportedProtocolVersion, "unsupported_protocol_version"),
        (.invalidUsername, "invalid_username"),
        (.usernameTaken, "username_taken"),
        (.roomNotFound, "room_not_found"),
        (.roomFull, "room_full"),
        (.gameInProgress, "game_in_progress"),
        (.alreadyInRoom, "already_in_room"),
        (.notInRoom, "not_in_room"),
        (.notHost, "not_host"),
        (.notEnoughPlayers, "not_enough_players"),
        (.invalidPhase, "invalid_phase"),
        (.detectionInProgress, "detection_in_progress"),
        (.staleAttempt, "stale_attempt"),
        (.unknownPlayer, "unknown_player"),
        (.sessionNotFound, "session_not_found"),
    ]

    public init(rawValue: String) {
        self = Self.known.first { $0.1 == rawValue }?.0 ?? .unknown(rawValue)
    }

    public var rawValue: String {
        if case .unknown(let raw) = self { return raw }
        return Self.known.first { $0.0 == self }!.1
    }
}
