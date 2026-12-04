import Foundation

/// Server → client messages (PROTOCOL.md §9). Unknown types decode to
/// `.unknown(type:)` so a newer server never crashes an older client (§3).
public enum ServerMessage: Sendable, Equatable {
    case roomJoined(RoomJoined)
    case roomState(RoomState)
    case roomClosed(RoomClosed)
    case niToken(ServerNIToken)
    case error(ServerError)
    case unknown(type: String)

    /// The envelope `type`.
    public var type: String {
        switch self {
        case .roomJoined: "room_joined"
        case .roomState: "room_state"
        case .roomClosed: "room_closed"
        case .niToken: "ni_token"
        case .error: "error"
        case .unknown(let type): type
        }
    }

    public struct RoomJoined: Codable, Sendable, Equatable {
        /// The recipient's own player ID.
        public var playerId: String
        /// Reserved for reconnect (Milestone 3). Keep in memory; never display.
        public var sessionToken: String
        public var room: RoomState
    }

    public struct RoomClosed: Codable, Sendable, Equatable {
        public var reason: RoomClosedReason
    }

    public struct ServerNIToken: Codable, Sendable, Equatable {
        public var attemptId: Int
        public var fromPlayerId: String
        /// Forwarded verbatim: base64 of the peer's serialized `NIDiscoveryToken`.
        public var token: String

        /// The decoded token bytes, or `nil` if `token` isn't valid base64.
        public var tokenData: Data? { Data(base64Encoded: token) }
    }

    public struct ServerError: Codable, Sendable, Equatable {
        public var code: ProtocolErrorCode
        /// Human-readable; for logs and fallback display only. Never parse it.
        public var message: String
        /// Echo of the failing request's `requestId`, if it had one.
        public var requestId: String?
    }
}

private struct RoomStatePayload: Codable {
    public var room: RoomState
}

private struct EmptyPayload: Codable {}

extension ServerMessage: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, payload
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "room_joined": self = .roomJoined(try c.decode(RoomJoined.self, forKey: .payload))
        case "room_state": self = .roomState(try c.decode(RoomStatePayload.self, forKey: .payload).room)
        case "room_closed": self = .roomClosed(try c.decode(RoomClosed.self, forKey: .payload))
        case "ni_token": self = .niToken(try c.decode(ServerNIToken.self, forKey: .payload))
        case "error": self = .error(try c.decode(ServerError.self, forKey: .payload))
        default: self = .unknown(type: type)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        switch self {
        case .roomJoined(let payload): try c.encode(payload, forKey: .payload)
        case .roomState(let room): try c.encode(RoomStatePayload(room: room), forKey: .payload)
        case .roomClosed(let payload): try c.encode(payload, forKey: .payload)
        case .niToken(let payload): try c.encode(payload, forKey: .payload)
        case .error(let payload): try c.encode(payload, forKey: .payload)
        case .unknown: try c.encode(EmptyPayload(), forKey: .payload)
        }
    }
}
