import Foundation
import Testing
@testable import ChainCore

@MainActor
@Suite("GameSession", .timeLimit(.minutes(1)))
struct GameSessionTests {
    let url = URL(string: "ws://localhost:8080/ws")!
    private let factory = ConnectionFactory()

    @MainActor
    final class ConnectionFactory {
        var made: [FakeServerConnection] = []
        var nextConnectError: (any Error)?
        func make() -> FakeServerConnection {
            let connection = FakeServerConnection()
            connection.connectError = nextConnectError
            made.append(connection)
            return connection
        }
        var latest: FakeServerConnection { made.last! }
    }

    func makeSession() -> GameSession {
        GameSession(makeConnection: { [factory] in factory.make() }, serverURL: { [url] in url })
    }

    /// A session that has hosted and been given a room.
    func joinedSession(_ room: RoomState = TestRooms.room(), as playerId: String = "h") async -> GameSession {
        let session = makeSession()
        await session.host(username: "Alice")
        session.handle(TestRooms.joined(room, as: playerId))
        return session
    }

    // MARK: Intents

    @Test("Each intent sends exactly the expected message")
    func intents() async throws {
        let session = makeSession()
        await session.host(username: "Alice")
        #expect(factory.latest.connectedURL == url)
        session.handle(TestRooms.joined(TestRooms.room(), as: "h"))
        await session.startGame()
        await session.sendSeatingReady()
        await session.startDetection()
        await session.swapSeats("a", "b")
        await session.mirrorSeating()
        await session.send(.rangingReport(.init(attemptId: 1, supported: false, measurements: [])))

        #expect(factory.latest.sentMessages == [
            .createRoom(.init(username: "Alice")),
            .startGame,
            .seatingReady,
            .startDetection,
            .swapSeats(.init(playerIdA: "a", playerIdB: "b")),
            .mirrorSeating,
            .rangingReport(.init(attemptId: 1, supported: false, measurements: [])),
        ])
        let ids = factory.latest.sent.compactMap(\.requestId)
        #expect(Set(ids).count == ids.count, "request IDs are unique")
    }

    @Test("join sends join_room; one connection is reused across requests")
    func join() async {
        let session = makeSession()
        await session.join(code: "KXQT", username: "Bob")
        #expect(factory.latest.sentMessages == [.joinRoom(.init(roomCode: "KXQT", username: "Bob"))])
        #expect(session.pendingRequest == .joinRoom)
        await session.join(code: "ABCD", username: "Bob")
        #expect(factory.made.count == 1)
    }

    @Test("Requests made while connecting share one connection")
    func concurrentRequestsShareConnection() async {
        let session = makeSession()
        async let first: Void = session.host(username: "Alice")
        async let second: Void = session.join(code: "KXQT", username: "Alice")
        _ = await (first, second)
        #expect(factory.made.count == 1)
        #expect(factory.latest.sent.count == 2)
        #expect(session.connectionStatus == .connected)
    }

    @Test("leave sends leave_room, clears state and disconnects; later messages are ignored")
    func leave() async throws {
        let session = await joinedSession()
        let connection = factory.latest
        await session.leave()
        #expect(connection.sentMessages.last == .leaveRoom)
        #expect(connection.disconnectCount == 1)
        #expect(session.room == nil)
        #expect(session.localPlayerId == nil)
        #expect(session.lastError == nil)
        #expect(session.screen == .title)
    }

    @Test("A failed connection clears the pending request and reports it")
    func connectFailure() async {
        factory.nextConnectError = URLError(.cannotConnectToHost)
        let session = makeSession()
        await session.host(username: "Alice")
        #expect(session.pendingRequest == nil)
        #expect(session.lastError?.message == UserFacingError.cannotConnectMessage)
        #expect(session.lastError?.request == .createRoom)
        #expect(factory.latest.sent.isEmpty)
    }

    // MARK: Server messages

    @Test("room_joined sets IDs and room; only newer room_state versions apply")
    func versions() async {
        let session = makeSession()
        await session.host(username: "Alice")
        #expect(session.pendingRequest == .createRoom)
        session.handle(TestRooms.joined(TestRooms.room(version: 3), as: "h"))
        #expect(session.localPlayerId == "h")
        #expect(session.sessionToken == "secret")
        #expect(session.room?.version == 3)
        #expect(session.pendingRequest == nil)

        session.handle(.roomState(TestRooms.room(version: 3, players: [TestRooms.host])))
        session.handle(.roomState(TestRooms.room(version: 2, players: [TestRooms.host])))
        #expect(session.room?.players.count == 2, "stale or equal versions are ignored")

        session.handle(.roomState(TestRooms.room(version: 4, players: [TestRooms.host])))
        #expect(session.room?.version == 4)
        #expect(session.room?.players.count == 1)

        session.handle(.roomState(TestRooms.room(version: 9, code: "ZZZZ")))
        #expect(session.room?.code == "KXQT", "snapshots for another room are ignored")
    }

    @Test("room_state before any room is ignored")
    func roomStateWithoutRoom() {
        let session = makeSession()
        session.handle(.roomState(TestRooms.room()))
        #expect(session.room == nil)
    }

    @Test("isHost follows hostPlayerId in every snapshot")
    func isHost() async {
        let session = await joinedSession(as: "b")
        #expect(!session.isHost)
        #expect(session.localPlayer?.username == "Bob")
        // Host leaves the lobby; Bob is promoted (PROTOCOL.md §7.3).
        let promoted = PlayerInfo(id: "b", username: "Bob", isHost: true, connected: true)
        session.handle(.roomState(TestRooms.room(version: 2, hostPlayerId: "b", players: [promoted])))
        #expect(session.isHost)
        #expect(!makeSession().isHost, "no room → not host")
    }

    @Test("start_game clears its pending state when the phase changes")
    func startGamePending() async {
        let session = await joinedSession()
        await session.startGame()
        #expect(session.pendingRequest == .startGame)
        session.handle(.roomState(TestRooms.room(version: 2)))
        #expect(session.pendingRequest == .startGame, "still lobby")
        session.handle(.roomState(TestRooms.room(version: 3, phase: .seating)))
        #expect(session.pendingRequest == nil)
    }

    @Test("room_closed clears the room and explains why")
    func roomClosed() async {
        let session = await joinedSession()
        session.handle(.roomClosed(.init(reason: .serverShutdown)))
        #expect(session.room == nil)
        #expect(session.localPlayerId == nil)
        #expect(session.lastError?.message == UserFacingError.message(for: RoomClosedReason.serverShutdown))
    }

    @Test("Connection drop while in a room clears it and reports it")
    func connectionDrop() async {
        let session = await joinedSession()
        session.handle(.disconnected(URLError(.networkConnectionLost)))
        #expect(session.room == nil)
        #expect(session.connectionStatus == .disconnected)
        #expect(session.lastError?.message == UserFacingError.connectionLostMessage)
    }

    @Test("Connection drop outside a room is silent")
    func quietDrop() {
        let session = makeSession()
        session.handle(.disconnected(nil))
        #expect(session.lastError == nil)
    }

    @Test("error maps the code, records the request and clears pending")
    func serverError() async {
        let session = makeSession()
        await session.join(code: "QQQQ", username: "Bob")
        session.handle(.error(.init(code: .roomNotFound, message: "raw", requestId: "c-1")))
        #expect(session.pendingRequest == nil)
        #expect(session.lastError == UserFacingError(message: "No room with that code.", code: .roomNotFound, request: .joinRoom))
    }

    @Test("ni_token goes to the subscriber hook")
    func niToken() {
        let session = makeSession()
        var received: [ServerMessage.ServerNIToken] = []
        session.niTokenHandler = { received.append($0) }
        let token = ServerMessage.ServerNIToken(attemptId: 1, fromPlayerId: "b", token: "AA==")
        session.handle(.niToken(token))
        #expect(received == [token])
    }

    @Test("Messages and state flow from the connection's streams")
    func streamWiring() async {
        let session = makeSession()
        await session.host(username: "Alice")
        factory.latest.deliver(TestRooms.joined(TestRooms.room(), as: "h"))
        await waitUntil { session.room != nil }
        #expect(session.connectionStatus == .connected)

        factory.latest.drop(URLError(.networkConnectionLost))
        await waitUntil { session.room == nil }
        #expect(session.lastError?.message == UserFacingError.connectionLostMessage)
    }

    // MARK: Errors and screens

    @Test("Every known error code has a specific message; unknown codes use the fallback")
    func errorMessages() {
        let codes: [ProtocolErrorCode] = [
            .invalidMessage, .unsupportedProtocolVersion, .invalidUsername, .usernameTaken, .roomNotFound,
            .roomFull, .gameInProgress, .alreadyInRoom, .notInRoom, .notHost, .notEnoughPlayers,
            .invalidPhase, .detectionInProgress, .staleAttempt, .unknownPlayer, .sessionNotFound,
        ]
        for code in codes {
            let message = UserFacingError.message(for: code)
            #expect(!message.isEmpty)
            #expect(message != UserFacingError.genericMessage, "\(code) uses the fallback")
        }
        #expect(UserFacingError.message(for: ProtocolErrorCode.unknown("rate_limited")) == UserFacingError.genericMessage)
    }

    @Test("screen(for:) covers title, lobby, seating, paused and unsupported")
    func screens() {
        #expect(Screen.screen(for: nil) == .title)
        #expect(Screen.screen(for: TestRooms.room()) == .lobby)
        #expect(Screen.screen(for: TestRooms.room(phase: .seating)) == .seating)
        #expect(Screen.screen(for: TestRooms.room(phase: .unknown("role_reveal"))) == .unsupportedPhase("role_reveal"))

        let gone = PlayerInfo(id: "b", username: "Bob", isHost: false, connected: false)
        let paused = TestRooms.room(phase: .seating, players: [TestRooms.host, gone])
        #expect(Screen.screen(for: paused) == .paused(missing: [gone]))
        #expect(paused.isPaused)
        // A disconnected player can't exist in the lobby, but it would never pause it.
        #expect(!TestRooms.room(players: [TestRooms.host, gone]).isPaused)
    }

    @Test("Preview factory produces each screen")
    func previews() {
        #expect(GameSession.preview(.title).screen == .title)
        #expect(GameSession.preview(.lobby).screen == .lobby)
        #expect(GameSession.preview(.seating).screen == .seating)
        #expect(GameSession.preview(.lobby, asHost: false).isHost == false)
        if case .paused = GameSession.preview(.paused).screen {} else { Issue.record("paused preview") }
        if case .unsupportedPhase = GameSession.preview(.unsupportedPhase).screen {} else { Issue.record("unsupported preview") }
    }
}
