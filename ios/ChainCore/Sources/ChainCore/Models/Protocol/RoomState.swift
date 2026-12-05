import Foundation

/// PROTOCOL.md §4.1. The authoritative room snapshot.
public struct RoomState: Codable, Sendable, Equatable {
    public var code: String
    /// Discard snapshots whose version is ≤ the last one applied for this room.
    public var version: Int
    public var phase: Phase
    public var hostPlayerId: String
    public var minPlayers: Int
    public var maxPlayers: Int
    /// In join order; the host is first.
    public var players: [PlayerInfo]
    /// Present only in `seating` and later phases.
    public var seating: SeatingState?
}

/// PROTOCOL.md §4.2.
public struct PlayerInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var username: String
    public var isHost: Bool
    public var connected: Bool

    public init(id: String, username: String, isHost: Bool, connected: Bool) {
        self.id = id
        self.username = username
        self.isHost = isHost
        self.connected = connected
    }
}

/// PROTOCOL.md §4.3.
public struct SeatingState: Codable, Sendable, Equatable {
    /// Player IDs clockwise. Each index is a stable seat slot; no player
    /// (the host included) is pinned to an index.
    public var order: [String]
    public var readyPlayerIds: [String]
    public var detection: DetectionState
}

/// PROTOCOL.md §4.4.
public struct DetectionState: Codable, Sendable, Equatable {
    public var status: DetectionStatus
    /// `0` = no attempt started yet.
    public var attemptId: Int
    public var windowMs: Int
    /// Only when `status == .complete`.
    public var missingPairs: Int?
    /// Only when `status == .failed`.
    public var failureReason: DetectionFailureReason?
    /// Only when `status` is `.complete` or `.failed`: each player's report
    /// for the attempt. Diagnostic only (the debug screen); not game logic.
    public var reports: [DetectionReport]?

    public init(
        status: DetectionStatus, attemptId: Int, windowMs: Int,
        missingPairs: Int? = nil, failureReason: DetectionFailureReason? = nil,
        reports: [DetectionReport]? = nil
    ) {
        self.status = status
        self.attemptId = attemptId
        self.windowMs = windowMs
        self.missingPairs = missingPairs
        self.failureReason = failureReason
        self.reports = reports
    }
}

/// PROTOCOL.md §4.4.1. One player's ranging report, as the server accepted it.
public struct DetectionReport: Codable, Sendable, Equatable {
    public var playerId: String
    public var supported: Bool
    public var measurements: [Measurement]

    public init(playerId: String, supported: Bool, measurements: [Measurement]) {
        self.playerId = playerId
        self.supported = supported
        self.measurements = measurements
    }
}

/// PROTOCOL.md §4.5.
public struct Measurement: Codable, Sendable, Equatable {
    public var peerId: String
    public var distanceMeters: Double
    public var sampleCount: Int

    public init(peerId: String, distanceMeters: Double, sampleCount: Int) {
        self.peerId = peerId
        self.distanceMeters = distanceMeters
        self.sampleCount = sampleCount
    }
}
