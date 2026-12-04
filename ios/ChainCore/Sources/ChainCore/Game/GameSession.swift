import Foundation
import Observation

/// The app's single source of truth: the server's latest `RoomState` plus a
/// little local state. Every screen is a function of this (#12).
@MainActor
@Observable
public final class GameSession {
    /// Requests that show a loading state until the server responds.
    public enum RequestKind: Hashable, Sendable {
        case createRoom, joinRoom, startGame
    }

    public enum ConnectionStatus: Equatable, Sendable {
        case disconnected, connecting, connected
    }

    public private(set) var connectionStatus = ConnectionStatus.disconnected
    public private(set) var room: RoomState?
    public private(set) var localPlayerId: String?
    /// Reserved for reconnect (Milestone 3). Never displayed.
    public private(set) var sessionToken: String?
    public private(set) var pendingRequest: RequestKind?
    /// Shown to the player; set to `nil` to dismiss.
    public var lastError: UserFacingError?
    /// Requests whose errors a screen is showing inline right now (e.g. the
    /// join sheet shows `join_room` errors next to the code field).
    public var inlineErrorRequests: Set<RequestKind> = []

    /// The error the root should show as an alert: `lastError`, unless a
    /// screen is showing it inline. (SwiftUI can't present a root alert over
    /// an open sheet anyway.)
    public var alertError: UserFacingError? {
        guard let lastError else { return nil }
        if let request = lastError.request, inlineErrorRequests.contains(request) { return nil }
        return lastError
    }

    /// Receives `ni_token` messages (the detection coordinator, #17).
    @ObservationIgnored public var niTokenHandler: (@MainActor (ServerMessage.ServerNIToken) -> Void)?

    public var isHost: Bool { localPlayerId != nil && localPlayerId == room?.hostPlayerId }
    public var localPlayer: PlayerInfo? { room?.players.first { $0.id == localPlayerId } }
    public var screen: Screen { Screen.screen(for: room) }

    @ObservationIgnored private let makeConnection: @MainActor () -> any ServerConnection
    @ObservationIgnored private let serverURL: @MainActor () -> URL
    @ObservationIgnored private var connection: (any ServerConnection)?
    @ObservationIgnored private var listeners: [Task<Void, Never>] = []
    @ObservationIgnored private var connecting: Task<Bool, Never>?
    @ObservationIgnored private var nextRequestNumber = 1

    public init(
        makeConnection: @escaping @MainActor () -> any ServerConnection,
        serverURL: @escaping @MainActor () -> URL
    ) {
        self.makeConnection = makeConnection
        self.serverURL = serverURL
    }

    // MARK: Intents

    public func host(username: String) async {
        await sendRequest(.createRoom(.init(username: username)), kind: .createRoom)
    }

    public func join(code: String, username: String) async {
        await sendRequest(.joinRoom(.init(roomCode: code, username: username)), kind: .joinRoom)
    }

    public func startGame() async {
        await sendRequest(.startGame, kind: .startGame)
    }

    public func sendSeatingReady() async { await send(.seatingReady) }
    public func startDetection() async { await send(.startDetection) }
    public func swapSeats(_ a: String, _ b: String) async { await send(.swapSeats(.init(playerIdA: a, playerIdB: b))) }
    public func mirrorSeating() async { await send(.mirrorSeating) }

    /// Leaves the room: the server is told, local state is cleared at once,
    /// and anything the old connection sends afterwards is ignored (§7.3).
    public func leave() async {
        if let connection { try? await connection.send(.leaveRoom) }
        tearDown()
    }

    /// Raw send, for the detection coordinator (#17).
    public func send(_ message: ClientMessage) async {
        guard let connection else { return }
        do {
            try await connection.send(message, requestId: makeRequestId())
        } catch {
            lastError = UserFacingError(message: UserFacingError.connectionLostMessage)
        }
    }

    // MARK: Server messages

    /// Applies one server message. Internal so tests can drive it directly.
    func handle(_ message: ServerMessage) {
        switch message {
        case .roomJoined(let joined):
            localPlayerId = joined.playerId
            sessionToken = joined.sessionToken
            room = joined.room
            pendingRequest = nil
        case .roomState(let state):
            guard let current = room, state.code == current.code, state.version > current.version else { return }
            room = state
            if pendingRequest == .startGame, state.phase != .lobby { pendingRequest = nil }
        case .roomClosed(let closed):
            clearRoom()
            lastError = UserFacingError(message: UserFacingError.message(for: closed.reason))
        case .niToken(let token):
            niTokenHandler?(token)
        case .error(let error):
            lastError = UserFacingError(
                message: UserFacingError.message(for: error.code), code: error.code, request: pendingRequest)
            pendingRequest = nil
        case .unknown:
            break
        }
    }

    /// Applies a connection state change. Internal for tests.
    func handle(_ state: ConnectionState) {
        switch state {
        case .connecting, .connected:
            break // ensureConnected() tracks these directly, without waiting on the stream
        case .disconnected:
            let wasInRoomOrWaiting = room != nil || pendingRequest != nil
            connection = nil
            connectionStatus = .disconnected
            if wasInRoomOrWaiting {
                clearRoom()
                lastError = UserFacingError(message: UserFacingError.connectionLostMessage)
            }
        }
    }

    // MARK: Internals

    private func sendRequest(_ message: ClientMessage, kind: RequestKind) async {
        lastError = nil
        pendingRequest = kind
        guard await ensureConnected() else {
            pendingRequest = nil
            lastError = UserFacingError(message: UserFacingError.cannotConnectMessage, request: kind)
            return
        }
        await send(message)
    }

    /// Connects if needed. Requests made while a connect is in flight wait for
    /// that same attempt instead of opening a second socket.
    private func ensureConnected() async -> Bool {
        if connection != nil, connectionStatus == .connected { return true }
        if let connecting { return await connecting.value }

        let connection = makeConnection()
        self.connection = connection
        connectionStatus = .connecting
        listen(to: connection)
        let url = serverURL()
        let attempt = Task { @MainActor [weak self] () -> Bool in
            do {
                try await connection.connect(to: url)
            } catch {
                guard let self else { return false }
                if self.connection === connection {
                    self.connection = nil
                    self.connectionStatus = .disconnected
                }
                return false
            }
            guard let self, self.connection === connection else { return false }
            self.connectionStatus = .connected
            return true
        }
        connecting = attempt
        let connected = await attempt.value
        connecting = nil
        return connected
    }

    private func listen(to connection: any ServerConnection) {
        listeners.append(Task { [weak self] in
            for await message in connection.messages {
                guard let self, self.connection === connection else { return }
                self.handle(message)
            }
        })
        listeners.append(Task { [weak self] in
            for await state in connection.state {
                guard let self, self.connection === connection else { return }
                self.handle(state)
            }
        })
    }

    private func tearDown() {
        let old = connection
        connection = nil
        listeners.forEach { $0.cancel() }
        listeners = []
        old?.disconnect()
        connectionStatus = .disconnected
        clearRoom()
    }

    private func clearRoom() {
        room = nil
        localPlayerId = nil
        sessionToken = nil
        pendingRequest = nil
    }

    private func makeRequestId() -> String {
        defer { nextRequestNumber += 1 }
        return "c-\(nextRequestNumber)"
    }
}
