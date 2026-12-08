import Foundation
import Observation

/// The app's single source of truth: the server's latest `RoomState` plus a
/// little local state. Every screen is a function of this (#12).
@MainActor
@Observable
public final class GameSession {
    /// Requests that show a loading state until the server responds.
    public enum RequestKind: Hashable, Sendable {
        case createRoom, joinRoom, startGame, startDetection
        /// Rejoin from the title screen's recent rooms: `resume_session`,
        /// falling back to `join_room` if the seat is gone.
        case rejoinRoom
    }

    /// How the room changed, for `roomChangeHandler`.
    public enum RoomChange: Equatable, Sendable {
        /// `room_joined`: a create/join, or a successful `resume_session`.
        /// Anything tied to the old socket (e.g. relayed tokens) is gone.
        case joined
        /// A newer `room_state` snapshot.
        case updated
        /// The session left the room, or the room closed.
        case cleared
    }

    public enum ConnectionStatus: Equatable, Sendable {
        case disconnected, connecting, connected
    }

    public private(set) var connectionStatus = ConnectionStatus.disconnected
    public private(set) var room: RoomState?
    public private(set) var localPlayerId: String?
    /// The key for `resume_session` after a dropped socket. Never displayed.
    public private(set) var sessionToken: String?
    public private(set) var pendingRequest: RequestKind?
    /// The socket dropped while in a room and the session is trying to get
    /// the seat back (`resume_session`). The room stays on screen meanwhile.
    public private(set) var isReconnecting = false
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
    /// Called after every change to `room` (the detection coordinator, #17).
    @ObservationIgnored public var roomChangeHandler: (@MainActor (RoomChange) -> Void)?

    public var isHost: Bool { localPlayerId != nil && localPlayerId == room?.hostPlayerId }
    public var localPlayer: PlayerInfo? { room?.players.first { $0.id == localPlayerId } }
    public var screen: Screen { Screen.screen(for: room) }

    @ObservationIgnored private let makeConnection: @MainActor () -> any ServerConnection
    @ObservationIgnored private let serverURL: @MainActor () -> URL
    @ObservationIgnored private var connection: (any ServerConnection)?
    @ObservationIgnored private var listeners: [Task<Void, Never>] = []
    @ObservationIgnored private var connecting: Task<Bool, Never>?
    /// Bumped by ``cancelPendingRequest()``, so a request whose connect
    /// finishes after being cancelled does nothing.
    @ObservationIgnored private var cancelCount = 0
    @ObservationIgnored private var nextRequestNumber = 1
    @ObservationIgnored private let reconnectDelays: [Duration]
    @ObservationIgnored private let sleep: @MainActor (Duration) async -> Void
    /// Bumped whenever a reconnect starts or stops, so an older loop exits.
    @ObservationIgnored private var reconnectGeneration = 0
    /// Counts sockets opened; lets returnedToForeground() tell whether the
    /// socket is still the one from before the app went to the background.
    @ObservationIgnored private var connectionEpoch = 0
    @ObservationIgnored private var epochAtBackground: Int?
    /// True while a reconnect loop is opening sockets. The loop handles its
    /// own connect failures (with backoff), so a failed attempt's
    /// `.disconnected` must not start another loop.
    @ObservationIgnored private var reconnectLoopRunning = false
    /// Rooms joined recently, for Rejoin. `nil` in tests that don't need it.
    @ObservationIgnored public let recentRooms: RecentRoomsStore?
    /// The recent room a pending `.rejoinRoom` request is for.
    @ObservationIgnored private var rejoining: RecentRoom?
    /// How invite links are built and read. `nil` turns invite links off.
    @ObservationIgnored public let joinLink: JoinLink?
    /// A room code from an invite link that the title screen hasn't picked
    /// up yet. The title screen clears it once it has.
    public var pendingInviteCode: String?

    /// Waits between reconnect attempts (after an immediate first try). The
    /// last value repeats until the server answers or the player leaves.
    public static let defaultReconnectDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(5)]

    public init(
        makeConnection: @escaping @MainActor () -> any ServerConnection,
        serverURL: @escaping @MainActor () -> URL,
        reconnectDelays: [Duration] = GameSession.defaultReconnectDelays,
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        recentRooms: RecentRoomsStore? = nil,
        joinLink: JoinLink? = nil
    ) {
        self.recentRooms = recentRooms
        self.joinLink = joinLink
        self.makeConnection = makeConnection
        self.serverURL = serverURL
        self.reconnectDelays = reconnectDelays.isEmpty ? [.seconds(1)] : reconnectDelays
        self.sleep = sleep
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
    /// The host's Detect seats / Re-detect button. Pending until a snapshot
    /// shows a new attempt (or the server rejects it).
    public func startDetection() async { await sendRequest(.startDetection, kind: .startDetection) }
    public func swapSeats(_ a: String, _ b: String) async { await send(.swapSeats(.init(playerIdA: a, playerIdB: b))) }
    public func mirrorSeating() async { await send(.mirrorSeating) }

    /// Gets back into a recent room. With a saved session key this resumes
    /// the old seat (paused games included); if the server says the seat is
    /// gone, or there's no key, it joins by code as a new player, which only
    /// works while the room is in the lobby.
    public func rejoin(_ recent: RecentRoom) async {
        guard room == nil, pendingRequest == nil else { return }
        rejoining = recent
        if let token = recent.sessionToken {
            await sendRequest(.resumeSession(.init(sessionToken: token)), kind: .rejoinRoom)
        } else {
            await sendRequest(.joinRoom(.init(roomCode: recent.code, username: recent.username)), kind: .rejoinRoom)
        }
    }

    /// Handles a URL the app was opened with. An invite link to another room
    /// while already in one asks the player to leave first; one for the room
    /// they're in does nothing. Returns whether it was an invite link.
    @discardableResult
    public func handleOpenURL(_ url: URL) -> Bool {
        guard let code = joinLink?.code(from: url) else { return false }
        if let room {
            if room.code != code {
                lastError = UserFacingError(message: "You're already in room \(room.code). Leave it first to join \(code).")
            }
        } else {
            pendingInviteCode = code
        }
        return true
    }

    /// What the Leave confirmation says. Leaving a started game is permanent
    /// for the leaver and pauses it for everyone else (PROTOCOL.md §7.3).
    public var leaveConfirmationMessage: String {
        guard let room else { return "" }
        guard room.phase == .lobby else {
            return room.isPaused
                ? "You won't be able to come back to this game."
                : "The game will stop for everyone, and you won't be able to come back to it."
        }
        guard isHost else { return "You'll leave this room." }
        guard let next = room.players.first(where: { $0.id != localPlayerId }) else {
            return "You're the only player, so the room will close."
        }
        return "\(next.username) will become the host."
    }

    /// Leaves the room: the server is told, local state is cleared at once,
    /// and anything the old connection sends afterwards is ignored (§7.3).
    /// Also stops any reconnect in progress.
    public func leave() async {
        if let room {
            // The session is revoked. A lobby can still be joined again by
            // code; a started game can't be re-entered at all.
            if room.phase == .lobby {
                recentRooms?.forgetSession(code: room.code)
            } else {
                recentRooms?.remove(code: room.code)
            }
        }
        stopReconnecting()
        if let connection, connectionStatus == .connected { try? await connection.send(.leaveRoom) }
        tearDown()
    }

    /// Call when the app goes to the background.
    public func enteredBackground() {
        epochAtBackground = connectionEpoch
    }

    /// Call when the app returns to the foreground. iOS usually closed the
    /// socket while the app was in the background, but may only report it
    /// later, so in a room this resumes on a fresh socket right away. If the
    /// old socket did survive, the server hands the seat to the new one
    /// (PROTOCOL.md §7.11), so this is always safe.
    ///
    /// Exception, found on a device: iOS may report the dead socket *before*
    /// the app becomes active, and the drop handler has then already resumed
    /// on a fresh socket. Replacing that healthy socket would cost a second
    /// resume (and a visible disconnect for everyone else), so if a new socket
    /// was opened since the app went to the background, keep it.
    public func returnedToForeground() {
        let backgroundEpoch = epochAtBackground
        epochAtBackground = nil
        guard room != nil else { return }
        if let backgroundEpoch, backgroundEpoch != connectionEpoch,
           connectionStatus == .connected || isReconnecting {
            return
        }
        startReconnecting()
    }

    /// Resumes if the session is in a room but not connected and isn't
    /// already reconnecting. Safe to call any time.
    public func resumeIfNeeded() {
        guard room != nil, connectionStatus != .connected, !isReconnecting else { return }
        startReconnecting()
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
            // A create/join, or a successful resume_session.
            if isReconnecting { stopReconnecting() }
            localPlayerId = joined.playerId
            sessionToken = joined.sessionToken
            room = joined.room
            pendingRequest = nil
            rejoining = nil
            if let me = joined.room.players.first(where: { $0.id == joined.playerId }) {
                recentRooms?.record(code: joined.room.code, username: me.username, sessionToken: joined.sessionToken)
            }
            roomChangeHandler?(.joined)
        case .roomState(let state):
            guard let current = room, state.code == current.code, state.version > current.version else { return }
            room = state
            if pendingRequest == .startGame, state.phase != .lobby { pendingRequest = nil }
            if pendingRequest == .startDetection,
               (state.seating?.detection.attemptId ?? 0) > (current.seating?.detection.attemptId ?? 0) {
                pendingRequest = nil
            }
            roomChangeHandler?(.updated)
        case .roomClosed(let closed):
            if let code = room?.code { recentRooms?.remove(code: code) }
            clearRoom()
            lastError = UserFacingError(message: UserFacingError.message(for: closed.reason))
        case .niToken(let token):
            niTokenHandler?(token)
        case .error(let error):
            if pendingRequest == .rejoinRoom, let recent = rejoining, handleRejoinError(error.code, for: recent) {
                return
            }
            if isReconnecting, error.code == .sessionNotFound {
                // Too late: the seat is gone (lobby grace period ended, or
                // the room was destroyed). Back to the title.
                if let code = room?.code { recentRooms?.forgetSession(code: code) }
                stopReconnecting()
                clearRoom()
            }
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
            if reconnectLoopRunning { return } // the loop retries on its own, with backoff
            dropConnection()
            if room != nil {
                // The server holds our seat (PROTOCOL.md §7.3): get it back.
                // An in-flight request is lost with the socket.
                pendingRequest = nil
                startReconnecting()
            } else if pendingRequest != nil {
                pendingRequest = nil
                lastError = UserFacingError(message: UserFacingError.connectionLostMessage)
            }
        }
    }

    /// Updates the recent rooms after a failed rejoin. Returns `true` if it
    /// handled the error itself (by falling back to joining by code).
    private func handleRejoinError(_ code: ProtocolErrorCode, for recent: RecentRoom) -> Bool {
        switch code {
        case .sessionNotFound where recent.sessionToken != nil:
            // The seat is gone, but the room may still be in the lobby.
            recentRooms?.forgetSession(code: recent.code)
            var fallback = recent
            fallback.sessionToken = nil
            rejoining = fallback
            Task { await self.send(.joinRoom(.init(roomCode: recent.code, username: recent.username))) }
            return true
        case .roomNotFound, .gameInProgress, .sessionNotFound:
            recentRooms?.remove(code: recent.code) // no way back in
        default:
            break
        }
        rejoining = nil
        return false
    }

    // MARK: Reconnect

    /// Starts (or restarts) resuming the seat on a fresh socket.
    private func startReconnecting() {
        guard let token = sessionToken else { return }
        reconnectGeneration += 1
        let generation = reconnectGeneration
        isReconnecting = true
        Task { [weak self] in
            await self?.reconnectLoop(token: token, generation: generation)
        }
    }

    private func stopReconnecting() {
        reconnectGeneration += 1
        isReconnecting = false
        reconnectLoopRunning = false
    }

    /// Opens a fresh socket and sends `resume_session`, retrying with
    /// backoff until a connect succeeds. The outcome then arrives as a
    /// message: `room_joined` (resumed) or `session_not_found` (gone). A drop
    /// before either restarts this loop.
    private func reconnectLoop(token: String, generation: Int) async {
        reconnectLoopRunning = true
        defer {
            // A newer loop may have started; only the current one clears it.
            if generation == reconnectGeneration { reconnectLoopRunning = false }
        }
        var attempt = 0
        while generation == reconnectGeneration, room != nil {
            if attempt > 0 {
                await sleep(reconnectDelays[min(attempt - 1, reconnectDelays.count - 1)])
                guard generation == reconnectGeneration, room != nil else { return }
            }
            attempt += 1
            dropConnection()
            guard await ensureConnected() else { continue }
            guard generation == reconnectGeneration else { return }
            // Connected: from here a drop is a real drop and must restart.
            reconnectLoopRunning = false
            await send(.resumeSession(.init(sessionToken: token)))
            return
        }
    }

    /// Whether a host, join or rejoin is waiting for the server to answer the
    /// connection, for example while a sleeping server starts up (up to about
    /// a minute on Render's free tier).
    public var isWaitingForConnection: Bool {
        pendingRequest != nil && room == nil && connectionStatus == .connecting
    }

    /// Gives up on a host, join or rejoin that's still in flight before a room
    /// arrives: closes the socket and clears the request, with no error shown.
    public func cancelPendingRequest() {
        guard pendingRequest != nil, room == nil else { return }
        cancelCount += 1
        pendingRequest = nil
        rejoining = nil
        dropConnection()
    }

    // MARK: Internals

    private func sendRequest(_ message: ClientMessage, kind: RequestKind) async {
        lastError = nil
        pendingRequest = kind
        let cancelsBefore = cancelCount
        let connected = await ensureConnected()
        guard cancelCount == cancelsBefore else { return } // cancelled meanwhile
        guard connected else {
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
        connectionEpoch += 1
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
        // A cancel may have dropped this attempt and a new one started.
        if connecting == attempt { connecting = nil }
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

    /// Forgets the current socket (closing it if still open). Anything it
    /// delivers afterwards is ignored.
    private func dropConnection() {
        let old = connection
        connection = nil
        connecting = nil
        listeners.forEach { $0.cancel() }
        listeners = []
        old?.disconnect()
        connectionStatus = .disconnected
    }

    private func tearDown() {
        stopReconnecting()
        dropConnection()
        clearRoom()
    }

    private func clearRoom() {
        let hadRoom = room != nil
        room = nil
        localPlayerId = nil
        sessionToken = nil
        pendingRequest = nil
        isReconnecting = false
        if hadRoom { roomChangeHandler?(.cleared) }
    }

    private func makeRequestId() -> String {
        defer { nextRequestNumber += 1 }
        return "c-\(nextRequestNumber)"
    }
}
