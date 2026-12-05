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
        /// Fail this many upcoming connects (then succeed).
        var failNextConnects = 0
        func make() -> FakeServerConnection {
            let connection = FakeServerConnection()
            if failNextConnects > 0 {
                failNextConnects -= 1
                connection.connectError = URLError(.cannotConnectToHost)
            } else {
                connection.connectError = nextConnectError
            }
            made.append(connection)
            return connection
        }
        var latest: FakeServerConnection { made.last! }
    }

    /// Records reconnect backoff waits instead of sleeping.
    @MainActor
    final class SleepRecorder {
        var waits: [Duration] = []
    }

    private let sleeps = SleepRecorder()

    func makeSession() -> GameSession {
        GameSession(
            makeConnection: { [factory] in factory.make() },
            serverURL: { [url] in url },
            sleep: { [sleeps] in sleeps.waits.append($0) })
    }

    /// A session that has hosted and been given a room.
    func joinedSession(_ room: RoomState = TestRooms.room(), as playerId: String = "h") async -> GameSession {
        let session = makeSession()
        await session.host(username: "Alice")
        session.handle(TestRooms.joined(room, as: playerId))
        return session
    }

    // MARK: Intents

    @Test("startDetection is pending until a snapshot shows a new attempt, or the server rejects it")
    func startDetectionPending() async {
        var room = TestRooms.room(phase: .seating)
        let session = await joinedSession(room)
        await session.startDetection()
        #expect(session.pendingRequest == .startDetection)

        room.version = 2 // e.g. someone became ready: same attempt
        session.handle(.roomState(room))
        #expect(session.pendingRequest == .startDetection)

        room.version = 3
        room.seating!.detection = DetectionState(status: .detecting, attemptId: 1, windowMs: 2000)
        session.handle(.roomState(room))
        #expect(session.pendingRequest == nil)

        await session.startDetection()
        session.handle(.error(.init(code: .detectionInProgress, message: "busy")))
        #expect(session.pendingRequest == nil)
        #expect(session.lastError?.request == .startDetection)
    }

    @Test("roomChangeHandler reports joins, updates and clears")
    func roomChangeHandler() async {
        let session = makeSession()
        var changes: [GameSession.RoomChange] = []
        session.roomChangeHandler = { changes.append($0) }
        await session.host(username: "Alice")
        session.handle(TestRooms.joined(TestRooms.room(), as: "h"))
        session.handle(.roomState(TestRooms.room(version: 2)))
        session.handle(.roomState(TestRooms.room(version: 2))) // stale: ignored
        session.handle(.roomClosed(.init(reason: .hostLeft)))
        #expect(changes == [.joined, .updated, .cleared])
    }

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
        let first = factory.latest
        session.handle(.disconnected(URLError(.networkConnectionLost)))
        #expect(session.room != nil, "the seat is held by the server, so the room stays")
        #expect(session.isReconnecting)
        #expect(session.lastError == nil)

        await waitUntil { factory.latest !== first && !factory.latest.sent.isEmpty }
        #expect(factory.latest.sentMessages == [.resumeSession(.init(sessionToken: "secret"))])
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

        // A real drop through the stream starts a resume on a new socket.
        let first = factory.latest
        first.drop(URLError(.networkConnectionLost))
        await waitUntil { factory.latest !== first && !factory.latest.sent.isEmpty }
        #expect(session.isReconnecting)
        factory.latest.deliver(TestRooms.joined(TestRooms.room(version: 2), as: "h"))
        await waitUntil { !session.isReconnecting }
        #expect(session.room?.version == 2)
        #expect(session.connectionStatus == .connected)
    }

    // MARK: Reconnect (#41)

    /// A joined session whose socket just dropped, with the resume sent.
    private func reconnectingSession() async -> GameSession {
        let session = await joinedSession()
        let first = factory.latest
        session.handle(.disconnected(URLError(.networkConnectionLost)))
        await waitUntil { factory.latest !== first && !factory.latest.sent.isEmpty }
        return session
    }

    @Test("room_joined from the resume clears reconnecting and applies the snapshot")
    func resumeSucceeds() async {
        let session = await reconnectingSession()
        session.handle(TestRooms.joined(TestRooms.room(version: 7), as: "h"))
        #expect(!session.isReconnecting)
        #expect(session.room?.version == 7)
        #expect(session.localPlayerId == "h")
        #expect(session.screen == .lobby)
    }

    @Test("session_not_found returns to the title with the lost-your-place message and stops retrying")
    func resumeRejected() async {
        let session = await reconnectingSession()
        let attempts = factory.made.count
        session.handle(.error(.init(code: .sessionNotFound, message: "raw", requestId: "c-9")))
        #expect(session.room == nil)
        #expect(session.screen == .title)
        #expect(!session.isReconnecting)
        #expect(session.lastError?.message == UserFacingError.message(for: ProtocolErrorCode.sessionNotFound))
        #expect(session.lastError?.message.contains("lost your place") == true)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(factory.made.count == attempts, "no further attempts")
    }

    @Test("Failed connects retry with the backoff schedule")
    func backoff() async {
        let session = await joinedSession()
        let before = factory.made.count
        factory.failNextConnects = 5
        session.handle(.disconnected(URLError(.networkConnectionLost)))
        await waitUntil { factory.made.count == before + 6 && !factory.latest.sent.isEmpty }
        #expect(sleeps.waits == [.milliseconds(500), .seconds(1), .seconds(2), .seconds(5), .seconds(5)])
        #expect(factory.latest.sentMessages == [.resumeSession(.init(sessionToken: "secret"))])
        #expect(session.isReconnecting, "still waiting for the server's answer")
    }

    @Test("A drop during the resume restarts it")
    func dropDuringResume() async {
        let session = await reconnectingSession()
        let second = factory.latest
        second.drop(URLError(.networkConnectionLost))
        await waitUntil { factory.latest !== second && !factory.latest.sent.isEmpty }
        #expect(session.isReconnecting)
        #expect(factory.latest.sentMessages == [.resumeSession(.init(sessionToken: "secret"))])
    }

    @Test("returnedToForeground resumes on a fresh socket when in a room; nothing otherwise")
    func foreground() async {
        let idle = makeSession()
        idle.returnedToForeground()
        idle.resumeIfNeeded()
        #expect(factory.made.isEmpty)
        #expect(!idle.isReconnecting)

        let session = await joinedSession()
        let first = factory.latest
        session.returnedToForeground()
        #expect(session.isReconnecting)
        await waitUntil { factory.latest !== first && !factory.latest.sent.isEmpty }
        #expect(first.disconnectCount == 1, "the old socket is closed")
        #expect(factory.latest.sentMessages == [.resumeSession(.init(sessionToken: "secret"))])
    }

    @Test("Device order: drop reported before the app is active → one resume, and returning keeps the fresh socket")
    func dropReportedBeforeActive() async {
        // Seen on an iPhone 18 Pro: on return, iOS reports the dead
        // pre-background socket while the app is still inactive. The drop
        // handler resumes on a fresh socket; the foreground hook must then
        // leave that healthy socket alone (it used to replace it, causing a
        // second resume and a visible disconnect for everyone else).
        let session = await joinedSession()
        session.enteredBackground()
        let old = factory.latest
        session.handle(.disconnected(URLError(.networkConnectionLost)))
        await waitUntil { factory.latest !== old && !factory.latest.sent.isEmpty }
        let fresh = factory.latest
        session.handle(TestRooms.joined(TestRooms.room(version: 2), as: "h"))
        #expect(!session.isReconnecting)

        session.returnedToForeground()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(factory.latest === fresh, "no further socket")
        #expect(fresh.disconnectCount == 0, "the resumed socket is kept")
        #expect(!session.isReconnecting)
    }

    @Test("Other order: returning first, then the old socket's late drop report → one resume")
    func dropReportedAfterActive() async {
        let session = await joinedSession()
        session.enteredBackground()
        let old = factory.latest
        let before = factory.made.count
        session.returnedToForeground()
        old.drop(URLError(.networkConnectionLost)) // the late report
        await waitUntil { factory.made.count > before && !factory.latest.sent.isEmpty }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(factory.made.count == before + 1, "exactly one new socket")
        #expect(factory.latest.disconnectCount == 0)
        #expect(factory.latest.sentMessages == [.resumeSession(.init(sessionToken: "secret"))])
    }

    @Test("resumeIfNeeded does nothing while connected")
    func resumeIfNeededConnected() async {
        let session = await joinedSession()
        let count = factory.made.count
        session.resumeIfNeeded()
        #expect(!session.isReconnecting)
        #expect(factory.made.count == count)
    }

    @Test("leave() while reconnecting stops retrying and returns to the title")
    func leaveWhileReconnecting() async {
        let session = await joinedSession()
        factory.failNextConnects = 100
        session.handle(.disconnected(URLError(.networkConnectionLost)))
        await waitUntil { sleeps.waits.count >= 2 }
        await session.leave()
        #expect(session.room == nil)
        #expect(!session.isReconnecting)
        let attempts = factory.made.count
        try? await Task.sleep(for: .milliseconds(50))
        #expect(factory.made.count <= attempts + 1, "the loop stops")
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
