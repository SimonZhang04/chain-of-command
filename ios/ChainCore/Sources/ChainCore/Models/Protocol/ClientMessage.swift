import Foundation

/// Client → server messages (PROTOCOL.md §7). Encoded inside the envelope
/// `{"type", "requestId"?, "payload"}`; see ``ClientEnvelope``.
public enum ClientMessage: Sendable, Equatable {
    case createRoom(CreateRoom)
    case joinRoom(JoinRoom)
    case leaveRoom
    /// Reclaim a seat after the socket dropped (PROTOCOL.md §7.11).
    case resumeSession(ResumeSession)
    case startGame
    case seatingReady
    case startDetection
    case niToken(ClientNIToken)
    case rangingReport(RangingReport)
    case swapSeats(SwapSeats)
    case mirrorSeating

    /// The envelope `type`.
    public var type: String {
        switch self {
        case .createRoom: "create_room"
        case .joinRoom: "join_room"
        case .leaveRoom: "leave_room"
        case .resumeSession: "resume_session"
        case .startGame: "start_game"
        case .seatingReady: "seating_ready"
        case .startDetection: "start_detection"
        case .niToken: "ni_token"
        case .rangingReport: "ranging_report"
        case .swapSeats: "swap_seats"
        case .mirrorSeating: "mirror_seating"
        }
    }

    public struct CreateRoom: Codable, Sendable, Equatable {
        public var protocolVersion: Int = GameProtocol.protocolVersion
        public var username: String

        public init(protocolVersion: Int = GameProtocol.protocolVersion, username: String) {
            self.protocolVersion = protocolVersion
            self.username = username
        }
    }

    public struct JoinRoom: Codable, Sendable, Equatable {
        public var protocolVersion: Int = GameProtocol.protocolVersion
        public var roomCode: String
        public var username: String

        public init(protocolVersion: Int = GameProtocol.protocolVersion, roomCode: String, username: String) {
            self.protocolVersion = protocolVersion
            self.roomCode = roomCode
            self.username = username
        }
    }

    public struct ResumeSession: Codable, Sendable, Equatable {
        public var protocolVersion: Int = GameProtocol.protocolVersion
        /// The `sessionToken` from this player's `room_joined`.
        public var sessionToken: String

        public init(protocolVersion: Int = GameProtocol.protocolVersion, sessionToken: String) {
            self.protocolVersion = protocolVersion
            self.sessionToken = sessionToken
        }
    }

    public struct ClientNIToken: Codable, Sendable, Equatable {
        public var attemptId: Int
        public var toPlayerId: String
        /// Standard base64 (with padding) of the serialized `NIDiscoveryToken`.
        public var token: String

        public init(attemptId: Int, toPlayerId: String, token: String) {
            self.attemptId = attemptId
            self.toPlayerId = toPlayerId
            self.token = token
        }

        public init(attemptId: Int, toPlayerId: String, tokenData: Data) {
            self.init(attemptId: attemptId, toPlayerId: toPlayerId, token: tokenData.base64EncodedString())
        }
    }

    public struct RangingReport: Codable, Sendable, Equatable {
        public var attemptId: Int
        public var supported: Bool
        /// Must be empty when `supported` is false.
        public var measurements: [Measurement]

        public init(attemptId: Int, supported: Bool, measurements: [Measurement]) {
            self.attemptId = attemptId
            self.supported = supported
            self.measurements = measurements
        }
    }

    public struct SwapSeats: Codable, Sendable, Equatable {
        public var playerIdA: String
        public var playerIdB: String

        public init(playerIdA: String, playerIdB: String) {
            self.playerIdA = playerIdA
            self.playerIdB = playerIdB
        }
    }
}

/// A client message plus its optional `requestId` (1–64 chars). The server
/// echoes `requestId` only in an `error` caused by that request.
public struct ClientEnvelope: Sendable, Equatable {
    public var message: ClientMessage
    public var requestId: String?

    public init(_ message: ClientMessage, requestId: String? = nil) {
        self.message = message
        self.requestId = requestId
    }
}

/// Payload for messages with no fields; encodes as `{}`.
private struct EmptyPayload: Codable {}

extension ClientEnvelope: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, requestId, payload
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        requestId = try c.decodeIfPresent(String.self, forKey: .requestId)
        switch type {
        case "create_room": message = .createRoom(try c.decode(ClientMessage.CreateRoom.self, forKey: .payload))
        case "join_room": message = .joinRoom(try c.decode(ClientMessage.JoinRoom.self, forKey: .payload))
        case "leave_room": message = .leaveRoom
        case "resume_session": message = .resumeSession(try c.decode(ClientMessage.ResumeSession.self, forKey: .payload))
        case "start_game": message = .startGame
        case "seating_ready": message = .seatingReady
        case "start_detection": message = .startDetection
        case "ni_token": message = .niToken(try c.decode(ClientMessage.ClientNIToken.self, forKey: .payload))
        case "ranging_report": message = .rangingReport(try c.decode(ClientMessage.RangingReport.self, forKey: .payload))
        case "swap_seats": message = .swapSeats(try c.decode(ClientMessage.SwapSeats.self, forKey: .payload))
        case "mirror_seating": message = .mirrorSeating
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: c, debugDescription: "Unknown client message type \(type)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(message.type, forKey: .type)
        try c.encodeIfPresent(requestId, forKey: .requestId)
        switch message {
        case .createRoom(let payload): try c.encode(payload, forKey: .payload)
        case .joinRoom(let payload): try c.encode(payload, forKey: .payload)
        case .resumeSession(let payload): try c.encode(payload, forKey: .payload)
        case .niToken(let payload): try c.encode(payload, forKey: .payload)
        case .rangingReport(let payload): try c.encode(payload, forKey: .payload)
        case .swapSeats(let payload): try c.encode(payload, forKey: .payload)
        case .leaveRoom, .startGame, .seatingReady, .startDetection, .mirrorSeating:
            try c.encode(EmptyPayload(), forKey: .payload)
        }
    }
}

extension ClientMessage: Codable {
    /// Decodes/encodes the envelope without a `requestId`.
    public init(from decoder: any Decoder) throws {
        self = try ClientEnvelope(from: decoder).message
    }

    public func encode(to encoder: any Encoder) throws {
        try ClientEnvelope(self).encode(to: encoder)
    }
}
