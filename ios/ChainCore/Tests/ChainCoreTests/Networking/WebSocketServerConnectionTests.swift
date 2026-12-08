import Foundation
import Testing
@testable import ChainCore

struct FakeTransportError: Error, Equatable {
    let reason: String
}

/// Scriptable stand-in for a WebSocket. Tests push frames or failures; the
/// connection's receive loop pulls them in order.
actor FakeWebSocketTransport: WebSocketTransport {
    private var inbox: [Result<WebSocketFrame, any Error>] = []
    private var waiter: CheckedContinuation<WebSocketFrame, any Error>?
    private(set) var sentTexts: [String] = []
    private(set) var pingCount = 0
    private(set) var isClosed = false
    private var openError: (any Error)?
    private var pingError: (any Error)?

    func failOpen(with error: any Error) { openError = error }
    /// Make open() hang (an unreachable server) until close() is called.
    func hangOnOpen() { hangsOnOpen = true }
    private var hangsOnOpen = false
    private var openWaiter: CheckedContinuation<Void, any Error>?
    func failPings(with error: any Error) { pingError = error }

    func push(_ frame: WebSocketFrame) { deliver(.success(frame)) }
    func pushText(_ text: String) { deliver(.success(.text(text))) }
    func fail(_ error: any Error) { deliver(.failure(error)) }

    private func deliver(_ result: Result<WebSocketFrame, any Error>) {
        if let waiter {
            self.waiter = nil
            waiter.resume(with: result)
        } else {
            inbox.append(result)
        }
    }

    // MARK: WebSocketTransport

    func open() async throws {
        if let openError { throw openError }
        if hangsOnOpen {
            try await withCheckedThrowingContinuation { openWaiter = $0 }
        }
    }

    func send(text: String) async throws {
        sentTexts.append(text)
    }

    func receive() async throws -> WebSocketFrame {
        if !inbox.isEmpty { return try inbox.removeFirst().get() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    func sendPing() async throws {
        pingCount += 1
        if let pingError { throw pingError }
    }

    func close() async {
        isClosed = true
        openWaiter?.resume(throwing: CancellationError())
        openWaiter = nil
        deliver(.failure(CancellationError()))
    }
}

@MainActor
@Suite("WebSocketServerConnection", .timeLimit(.minutes(1)))
struct WebSocketServerConnectionTests {
    let transport = FakeWebSocketTransport()
    let url = URL(string: "ws://localhost:8080/ws")!

    func makeConnection(pingInterval: Duration = .seconds(3600), connectTimeout: Duration = .seconds(3600)) -> WebSocketServerConnection {
        WebSocketServerConnection(
            pingInterval: pingInterval, connectTimeout: connectTimeout,
            makeTransport: { [transport] _ in transport })
    }

    @Test("An unreachable server times out instead of hanging; the socket is closed")
    func connectTimeout() async throws {
        await transport.hangOnOpen()
        let connection = makeConnection(connectTimeout: .milliseconds(50))
        await #expect(throws: ServerConnectionError.timedOut) { try await connection.connect(to: url) }
        let states = await allStates(connection)
        #expect(states.last?.isDisconnected == true)
        await waitUntil { await transport.isClosed }
    }

    @Test("Default connect timeout covers a cold start (75 s)")
    func defaultConnectTimeout() {
        #expect(WebSocketServerConnection.defaultConnectTimeout == .seconds(75))
    }

    private func roomClosed(_ reason: String) -> String {
        #"{"type":"room_closed","payload":{"reason":"\#(reason)"}}"#
    }

    /// Collects state changes until the stream finishes.
    private func allStates(_ connection: WebSocketServerConnection) async -> [ConnectionState] {
        var states: [ConnectionState] = []
        for await state in connection.state { states.append(state) }
        return states
    }

    @Test("connect reports .connecting then .connected")
    func connects() async throws {
        let connection = makeConnection()
        try await connection.connect(to: url)
        var iterator = connection.state.makeAsyncIterator()
        #expect(await iterator.next().map { if case .connecting = $0 { true } else { false } } == true)
        #expect(await iterator.next().map { if case .connected = $0 { true } else { false } } == true)
        connection.disconnect()
    }

    @Test("Messages are yielded in order")
    func messagesInOrder() async throws {
        let connection = makeConnection()
        try await connection.connect(to: url)
        await transport.pushText(roomClosed("host_left"))
        await transport.pushText(#"{"type":"ni_token","payload":{"attemptId":2,"fromPlayerId":"b","token":"AA=="}}"#)
        await transport.pushText(roomClosed("server_shutdown"))

        var received: [ServerMessage] = []
        for await message in connection.messages {
            received.append(message)
            if received.count == 3 { break }
        }
        #expect(received == [
            .roomClosed(.init(reason: .hostLeft)),
            .niToken(.init(attemptId: 2, fromPlayerId: "b", token: "AA==")),
            .roomClosed(.init(reason: .serverShutdown)),
        ])
        connection.disconnect()
    }

    @Test("Malformed, binary and unknown-type frames are skipped; later frames still arrive")
    func skipsBadFrames() async throws {
        let connection = makeConnection()
        try await connection.connect(to: url)
        await transport.pushText("not json")
        await transport.pushText(#"{"type":"room_state","payload":{"room":{"code":"KXQT"}}}"#) // missing fields
        await transport.push(.binary(Data([1, 2, 3])))
        await transport.pushText(#"{"type":"from_the_future","payload":{}}"#)
        await transport.pushText(roomClosed("host_left"))

        var iterator = connection.messages.makeAsyncIterator()
        #expect(await iterator.next() == .roomClosed(.init(reason: .hostLeft)))
        connection.disconnect()
    }

    @Test("Transport failure → .disconnected(error), streams finish, socket closed")
    func transportFailure() async throws {
        let connection = makeConnection()
        try await connection.connect(to: url)
        await transport.fail(FakeTransportError(reason: "reset"))

        let states = await allStates(connection)
        guard case .disconnected(let error)? = states.last else {
            Issue.record("Last state was \(String(describing: states.last))")
            return
        }
        #expect(error as? FakeTransportError == FakeTransportError(reason: "reset"))
        var messages = connection.messages.makeAsyncIterator()
        #expect(await messages.next() == nil, "messages finishes on disconnect")
        await #expect(throws: ServerConnectionError.notConnected) { try await connection.send(.startGame) }
    }

    @Test("Failed open → throws and reports .disconnected")
    func openFailure() async throws {
        await transport.failOpen(with: FakeTransportError(reason: "refused"))
        let connection = makeConnection()
        await #expect(throws: FakeTransportError(reason: "refused")) { try await connection.connect(to: url) }
        let states = await allStates(connection)
        #expect(states.count == 2)
        #expect(states.last?.isDisconnected == true)
    }

    @Test("disconnect() → .disconnected(nil) and closes the socket")
    func deliberateDisconnect() async throws {
        let connection = makeConnection()
        try await connection.connect(to: url)
        connection.disconnect()
        let states = await allStates(connection)
        guard case .disconnected(let error)? = states.last else {
            Issue.record("Expected .disconnected")
            return
        }
        #expect(error == nil)
        await waitUntil { await transport.isClosed }
        await #expect(throws: ServerConnectionError.alreadyUsed) { try await connection.connect(to: url) }
    }

    @Test("send encodes the envelope, including requestId")
    func sendEncodesEnvelope() async throws {
        let connection = makeConnection()
        await #expect(throws: ServerConnectionError.notConnected) { try await connection.send(.startGame) }

        try await connection.connect(to: url)
        try await connection.send(.joinRoom(.init(roomCode: "kxqt", username: "Bob")), requestId: "c-1")
        try await connection.send(.leaveRoom)

        let sent = await transport.sentTexts
        try #require(sent.count == 2)
        let join = try JSONSerialization.jsonObject(with: Data(sent[0].utf8)) as? NSDictionary
        #expect(join == [
            "type": "join_room",
            "requestId": "c-1",
            "payload": ["protocolVersion": 1, "roomCode": "kxqt", "username": "Bob"],
        ] as NSDictionary)
        let leave = try JSONSerialization.jsonObject(with: Data(sent[1].utf8)) as? NSDictionary
        #expect(leave == ["type": "leave_room", "payload": [:] as NSDictionary] as NSDictionary)
        connection.disconnect()
    }

    @Test("Client pings on the interval; a failed ping disconnects")
    func pings() async throws {
        let connection = makeConnection(pingInterval: .milliseconds(10))
        try await connection.connect(to: url)
        await waitUntil { await transport.pingCount >= 3 }

        await transport.failPings(with: FakeTransportError(reason: "no pong"))
        let states = await allStates(connection)
        guard case .disconnected(let error)? = states.last else {
            Issue.record("Expected .disconnected")
            return
        }
        #expect(error as? FakeTransportError == FakeTransportError(reason: "no pong"))
    }

    @Test("Default ping interval is 20 s")
    func defaultPingInterval() {
        #expect(WebSocketServerConnection.defaultPingInterval == .seconds(20))
    }
}

/// Polls `condition` until true (bounded by the suite's time limit).
@MainActor
func waitUntil(_ condition: () async -> Bool) async {
    while !(await condition()) {
        try? await Task.sleep(for: .milliseconds(5))
    }
}
