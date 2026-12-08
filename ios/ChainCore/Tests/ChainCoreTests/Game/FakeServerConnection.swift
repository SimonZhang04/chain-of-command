import Foundation
@testable import ChainCore

/// Scriptable `ServerConnection`: records what's sent, and lets tests push
/// server messages and connection state changes.
@MainActor
final class FakeServerConnection: ServerConnection {
    let messages: AsyncStream<ServerMessage>
    let state: AsyncStream<ConnectionState>
    private let messageContinuation: AsyncStream<ServerMessage>.Continuation
    private let stateContinuation: AsyncStream<ConnectionState>.Continuation

    private(set) var sent: [ClientEnvelope] = []
    private(set) var connectedURL: URL?
    private(set) var disconnectCount = 0
    var connectError: (any Error)?
    /// When true, `connect` waits until ``finishConnect()`` (a slow server).
    var holdsConnect = false
    private var heldConnect: CheckedContinuation<Void, Never>?

    var sentMessages: [ClientMessage] { sent.map(\.message) }

    init() {
        (messages, messageContinuation) = AsyncStream.makeStream()
        (state, stateContinuation) = AsyncStream.makeStream()
    }

    func connect(to url: URL) async throws {
        stateContinuation.yield(.connecting)
        if holdsConnect {
            await withCheckedContinuation { heldConnect = $0 }
        }
        if let connectError {
            stateContinuation.yield(.disconnected(connectError))
            throw connectError
        }
        connectedURL = url
        stateContinuation.yield(.connected)
    }

    func send(_ message: ClientMessage, requestId: String?) async throws {
        sent.append(ClientEnvelope(message, requestId: requestId))
    }

    func disconnect() {
        disconnectCount += 1
        stateContinuation.yield(.disconnected(nil))
        stateContinuation.finish()
        messageContinuation.finish()
    }

    // MARK: Test controls

    /// Lets a held `connect` finish.
    func finishConnect() {
        heldConnect?.resume()
        heldConnect = nil
    }
    var isHoldingConnect: Bool { heldConnect != nil }

    func deliver(_ message: ServerMessage) { messageContinuation.yield(message) }
    func drop(_ error: any Error) {
        stateContinuation.yield(.disconnected(error))
        stateContinuation.finish()
        messageContinuation.finish()
    }
}

/// Builds rooms for tests.
enum TestRooms {
    static let host = PlayerInfo(id: "h", username: "Alice", isHost: true, connected: true)
    static let bob = PlayerInfo(id: "b", username: "Bob", isHost: false, connected: true)

    static func room(
        version: Int = 1,
        phase: Phase = .lobby,
        hostPlayerId: String = "h",
        players: [PlayerInfo] = [host, bob],
        code: String = "KXQT"
    ) -> RoomState {
        RoomState(
            code: code, version: version, phase: phase, hostPlayerId: hostPlayerId,
            minPlayers: 2, maxPlayers: 10, players: players,
            seating: phase == .lobby ? nil : SeatingState(
                order: players.map(\.id), readyPlayerIds: [],
                detection: DetectionState(status: .pending, attemptId: 0, windowMs: 2000)))
    }

    static func joined(_ room: RoomState, as playerId: String) -> ServerMessage {
        .roomJoined(.init(playerId: playerId, sessionToken: "secret", room: room))
    }
}
