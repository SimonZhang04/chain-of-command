import Foundation
import Testing
@testable import ChainCore

/// Locates `protocol/fixtures`, read straight from the repository (no bundling).
enum Fixtures {
    static var directory: URL? {
        let url = RepoPaths.repoRoot.appending(path: "protocol/fixtures")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Every `*.json` file name, enumerated (never hard-coded) so new fixtures are picked up.
    static var names: [String] {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return files.filter { $0.hasSuffix(".json") }.sorted()
    }

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: try #require(directory).appending(path: name))
    }
}

/// Generic JSON for comparison, ignoring key order and whitespace.
private func jsonObject(_ data: Data) throws -> Any {
    try JSONSerialization.jsonObject(with: data)
}

/// Exact semantic equality; numbers compare by value (`0` == `0.0`).
private func jsonEqual(_ a: Any, _ b: Any) -> Bool {
    (a as? NSObject)?.isEqual(b) ?? false
}

/// Every key/value in `subset` equals `superset`'s value at the same path;
/// `superset` may have extra keys (PROTOCOL README, forward-compat fixtures).
private func jsonIsSubset(_ subset: Any, of superset: Any) -> Bool {
    switch (subset, superset) {
    case let (sub as [String: Any], sup as [String: Any]):
        return sub.allSatisfy { key, value in sup[key].map { jsonIsSubset(value, of: $0) } ?? false }
    case let (sub as [Any], sup as [Any]):
        return sub.count == sup.count && zip(sub, sup).allSatisfy { jsonIsSubset($0, of: $1) }
    default:
        return jsonEqual(subset, superset)
    }
}

@Suite("Protocol fixtures")
struct ProtocolFixtureTests {
    @Test("protocol/fixtures is found and non-empty")
    func fixturesPresent() {
        #expect(Fixtures.directory != nil, "protocol/fixtures not found at \(RepoPaths.repoRoot.path)")
        #expect(Fixtures.names.count >= 20)
    }

    @Test("Every fixture decodes as the type its filename implies and re-encodes to the same JSON",
          arguments: Fixtures.names)
    func roundTrip(fileName: String) throws {
        // <direction>.<type>[.<variant>].json
        let parts = fileName.dropLast(".json".count).split(separator: ".", omittingEmptySubsequences: false)
        try #require(parts.count >= 2, "Bad fixture name \(fileName)")
        let direction = parts[0], type = String(parts[1])
        let isForwardCompat = parts.count >= 3 && parts[2].hasPrefix("unknown_")

        let data = try Fixtures.data(fileName)
        let reencoded: Data
        switch direction {
        case "client":
            let envelope = try JSONDecoder().decode(ClientEnvelope.self, from: data)
            #expect(envelope.message.type == type)
            reencoded = try JSONEncoder().encode(envelope)
        case "server":
            let message = try JSONDecoder().decode(ServerMessage.self, from: data)
            if case .unknown = message {
                Issue.record("\(fileName): no typed model for server message type \(type)")
                return
            }
            #expect(message.type == type)
            reencoded = try JSONEncoder().encode(message)
        default:
            Issue.record("\(fileName): unmapped fixture direction \(direction)")
            return
        }

        let original = try jsonObject(data)
        let roundTripped = try jsonObject(reencoded)
        if isForwardCompat {
            #expect(jsonIsSubset(roundTripped, of: original), "\(fileName) re-encoded output isn't a subset of the fixture")
        } else {
            #expect(jsonEqual(roundTripped, original),
                    "\(fileName) round trip differs:\n\(String(decoding: reencoded, as: UTF8.self))")
        }
    }

    @Test("Unknown phase decodes to .unknown(\"role_reveal\"); extra fields are ignored")
    func unknownPhase() throws {
        let message = try JSONDecoder().decode(ServerMessage.self, from: Fixtures.data("server.room_state.unknown_phase.json"))
        guard case .roomState(let room) = message else {
            Issue.record("Expected room_state, got \(message)")
            return
        }
        #expect(room.phase == .unknown("role_reveal"))
        #expect(room.phase.rawValue == "role_reveal")
        #expect(room.players.count == 4)
        #expect(room.seating?.detection.status == .complete)
    }

    @Test("Seating fixtures decode their detection details")
    func detectionDetails() throws {
        func detection(_ name: String) throws -> DetectionState? {
            guard case .roomState(let room) = try JSONDecoder().decode(ServerMessage.self, from: Fixtures.data(name)) else { return nil }
            return room.seating?.detection
        }
        #expect(try detection("server.room_state.seating_pending.json")
                == DetectionState(status: .pending, attemptId: 0, windowMs: 4000))
        #expect(try detection("server.room_state.seating_complete_missing_pairs.json")?.missingPairs == 3)
        #expect(try detection("server.room_state.seating_failed.json")?.failureReason == .insufficientData)
        guard case .roomState(let lobby) = try JSONDecoder().decode(ServerMessage.self, from: Fixtures.data("server.room_state.lobby.json")) else {
            Issue.record("Expected room_state")
            return
        }
        #expect(lobby.seating == nil)
        #expect(lobby.phase == .lobby)
    }
}

@Suite("Protocol forward compatibility")
struct ProtocolForwardCompatibilityTests {
    private func decodeServer(_ json: String) throws -> ServerMessage {
        try JSONDecoder().decode(ServerMessage.self, from: Data(json.utf8))
    }

    @Test("Unknown server message type → .unknown(type:)")
    func unknownMessageType() throws {
        let message = try decodeServer(#"{"type":"vote_results","payload":{"tally":[1,2]}}"#)
        #expect(message == .unknown(type: "vote_results"))
    }

    @Test("Unknown error code → .unknown, message preserved")
    func unknownErrorCode() throws {
        let message = try decodeServer(#"{"type":"error","payload":{"code":"rate_limited","message":"Slow down."}}"#)
        #expect(message == .error(.init(code: .unknown("rate_limited"), message: "Slow down.", requestId: nil)))
    }

    @Test("Unknown detection status, failure reason and close reason decode")
    func otherOpenEnums() throws {
        let enums = try JSONDecoder().decode(
            [String: String].self, from: Data(#"{"a":"paused","b":"too_noisy","c":"maintenance"}"#.utf8))
        #expect(DetectionStatus(rawValue: enums["a"]!) == .unknown("paused"))
        #expect(DetectionFailureReason(rawValue: enums["b"]!) == .unknown("too_noisy"))
        let closed = try decodeServer(#"{"type":"room_closed","payload":{"reason":"maintenance"}}"#)
        #expect(closed == .roomClosed(.init(reason: .unknown("maintenance"))))
    }

    @Test("Every known error code round-trips its raw value")
    func errorCodes() {
        let raws = ["invalid_message", "unsupported_protocol_version", "invalid_username", "username_taken",
                    "room_not_found", "room_full", "game_in_progress", "already_in_room", "not_in_room",
                    "not_host", "not_enough_players", "invalid_phase", "detection_in_progress",
                    "stale_attempt", "unknown_player", "session_not_found"]
        for raw in raws {
            let code = ProtocolErrorCode(rawValue: raw)
            if case .unknown = code { Issue.record("\(raw) decoded as unknown") }
            #expect(code.rawValue == raw)
        }
    }

    @Test("null optional fields are treated as absent")
    func nullOptionals() throws {
        let message = try decodeServer(#"{"type":"error","payload":{"code":"not_host","message":"m","requestId":null}}"#)
        #expect(message == .error(.init(code: .notHost, message: "m", requestId: nil)))
    }

    @Test("Payload-less client messages encode \"payload\": {}")
    func emptyPayload() throws {
        let data = try JSONEncoder().encode(ClientEnvelope(.startGame, requestId: "c-7"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["type"] as? String == "start_game")
        #expect(object["requestId"] as? String == "c-7")
        #expect((object["payload"] as? [String: Any])?.isEmpty == true)
    }

    @Test("create_room and join_room default to protocol version 1")
    func protocolVersion() {
        #expect(GameProtocol.protocolVersion == 1)
        #expect(ClientMessage.CreateRoom(username: "A").protocolVersion == 1)
        #expect(ClientMessage.JoinRoom(roomCode: "KXQT", username: "B").protocolVersion == 1)
    }

    @Test("NI tokens convert to and from base64")
    func tokenBase64() {
        let bytes = Data([0, 1, 2, 250, 255])
        let outgoing = ClientMessage.ClientNIToken(attemptId: 1, toPlayerId: "p", tokenData: bytes)
        #expect(outgoing.token == "AAEC+v8=")
        let incoming = ServerMessage.ServerNIToken(attemptId: 1, fromPlayerId: "p", token: outgoing.token)
        #expect(incoming.tokenData == bytes)
        #expect(ServerMessage.ServerNIToken(attemptId: 1, fromPlayerId: "p", token: "%%%").tokenData == nil)
    }
}
