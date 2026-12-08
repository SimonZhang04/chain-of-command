import Foundation
import os

public enum ConnectionState: Sendable {
    case connecting
    case connected
    /// The socket closed. `nil` error means a deliberate `disconnect()`.
    case disconnected((any Error)?)

    public var isDisconnected: Bool {
        if case .disconnected = self { return true }
        return false
    }
}

public enum ServerConnectionError: Error, Equatable {
    /// `connect` was called on a connection that was already used.
    case alreadyUsed
    /// `send` was called before `connect` succeeded or after disconnecting.
    case notConnected
    /// The server didn't answer the opening handshake in time.
    case timedOut
}

/// One WebSocket session with the game server (PROTOCOL.md §1).
///
/// A connection is single-use: `connect` once; after it disconnects (either
/// side), both streams finish, and the app creates a new connection to try
/// again. Resuming the seat on the new connection is `GameSession`'s job.
///
/// `@MainActor` because its only consumer, the game session store (#12), is
/// main-actor UI state. All socket I/O is `await`ed, so the main thread never
/// blocks. Each stream supports a single consumer.
@MainActor
public protocol ServerConnection: AnyObject {
    /// Decoded server messages, in arrival order. Finishes on disconnect.
    var messages: AsyncStream<ServerMessage> { get }
    /// `.connecting` → `.connected` → `.disconnected`. Finishes after `.disconnected`.
    var state: AsyncStream<ConnectionState> { get }

    func connect(to url: URL) async throws
    /// Sends one message. `requestId` is echoed back only in an `error` this
    /// request causes, so callers can match failures to requests.
    func send(_ message: ClientMessage, requestId: String?) async throws
    func disconnect()
}

extension ServerConnection {
    public func send(_ message: ClientMessage) async throws {
        try await send(message, requestId: nil)
    }
}

@MainActor
public final class WebSocketServerConnection: ServerConnection {
    /// PROTOCOL.md §1: clients SHOULD ping every 20 s.
    public static let defaultPingInterval: Duration = .seconds(20)
    /// How long `connect` waits for the server before giving up. Long enough
    /// for a sleeping server to start (Render's free tier takes 30-60 s after
    /// 15 minutes idle); the title screen says so and offers Cancel after a
    /// few seconds, so an unreachable server isn't a silent spinner.
    public static let defaultConnectTimeout: Duration = .seconds(75)

    public let messages: AsyncStream<ServerMessage>
    public let state: AsyncStream<ConnectionState>

    private let messagesContinuation: AsyncStream<ServerMessage>.Continuation
    private let stateContinuation: AsyncStream<ConnectionState>.Continuation
    private let makeTransport: @Sendable (URL) -> any WebSocketTransport
    private let pingInterval: Duration
    private let connectTimeout: Duration
    private let logger = Logger(subsystem: "com.chainofcommand.app", category: "Networking")

    private enum Lifecycle {
        case idle, connecting, connected, finished
    }

    private var lifecycle = Lifecycle.idle
    private var transport: (any WebSocketTransport)?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?

    public init(
        pingInterval: Duration = defaultPingInterval,
        connectTimeout: Duration = defaultConnectTimeout,
        makeTransport: @escaping @Sendable (URL) -> any WebSocketTransport = { URLSessionWebSocketTransport(url: $0) }
    ) {
        self.pingInterval = pingInterval
        self.connectTimeout = connectTimeout
        self.makeTransport = makeTransport
        (messages, messagesContinuation) = AsyncStream.makeStream(of: ServerMessage.self)
        (state, stateContinuation) = AsyncStream.makeStream(of: ConnectionState.self)
    }

    public func connect(to url: URL) async throws {
        guard lifecycle == .idle else { throw ServerConnectionError.alreadyUsed }
        lifecycle = .connecting
        stateContinuation.yield(.connecting)

        let transport = makeTransport(url)
        self.transport = transport
        do {
            try await open(transport, timeout: connectTimeout)
        } catch {
            finish(with: error)
            throw error
        }
        // disconnect() may have been called while opening.
        guard lifecycle == .connecting else { throw ServerConnectionError.notConnected }

        lifecycle = .connected
        stateContinuation.yield(.connected)
        receiveTask = Task { [weak self] in await self?.receiveLoop(transport) }
        pingTask = Task { [weak self, pingInterval] in await self?.pingLoop(transport, interval: pingInterval) }
    }

    public func send(_ message: ClientMessage, requestId: String?) async throws {
        guard lifecycle == .connected, let transport else { throw ServerConnectionError.notConnected }
        let data = try JSONEncoder().encode(ClientEnvelope(message, requestId: requestId))
        try await transport.send(text: String(decoding: data, as: UTF8.self))
    }

    public func disconnect() {
        finish(with: nil)
    }

    // MARK: Internals

    /// Opens the transport, or throws `.timedOut` if it hasn't answered in
    /// time. The open isn't awaited past the deadline (a hung handshake
    /// doesn't respond to cancellation); `finish` closes the socket instead.
    private func open(_ transport: any WebSocketTransport, timeout: Duration) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let gate = ResumeOnce(continuation)
            let timer = Task { @MainActor in
                guard (try? await Task.sleep(for: timeout)) != nil else { return } // cancelled
                gate.resume(with: .failure(ServerConnectionError.timedOut))
            }
            Task { @MainActor in
                do {
                    try await transport.open()
                    gate.resume(with: .success(()))
                } catch {
                    gate.resume(with: .failure(error))
                }
                timer.cancel()
            }
        }
    }

    private func receiveLoop(_ transport: any WebSocketTransport) async {
        let decoder = JSONDecoder()
        while lifecycle == .connected {
            let frame: WebSocketFrame
            do {
                frame = try await transport.receive()
            } catch {
                finish(with: error)
                return
            }
            guard case .text(let text) = frame else {
                logger.error("Dropping binary frame (PROTOCOL.md §1 allows text only)")
                continue
            }
            do {
                let message = try decoder.decode(ServerMessage.self, from: Data(text.utf8))
                if case .unknown(let type) = message {
                    logger.notice("Ignoring unknown server message type \(type, privacy: .public)")
                    continue
                }
                messagesContinuation.yield(message)
            } catch {
                logger.error("Dropping undecodable frame: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func pingLoop(_ transport: any WebSocketTransport, interval: Duration) async {
        while lifecycle == .connected {
            do {
                try await Task.sleep(for: interval)
            } catch {
                return // cancelled
            }
            guard lifecycle == .connected else { return }
            do {
                try await transport.sendPing()
            } catch {
                finish(with: error)
                return
            }
        }
    }

    /// Ends the connection once: reports `.disconnected`, finishes both
    /// streams, stops the loops and closes the socket.
    private func finish(with error: (any Error)?) {
        guard lifecycle != .finished else { return }
        let wasOpen = lifecycle != .idle
        lifecycle = .finished
        if let error {
            logger.notice("Disconnected: \(String(describing: error), privacy: .public)")
        }
        stateContinuation.yield(.disconnected(error))
        stateContinuation.finish()
        messagesContinuation.finish()
        receiveTask?.cancel()
        pingTask?.cancel()
        if wasOpen, let transport {
            Task { await transport.close() }
        }
    }
}

/// Resumes a continuation at most once (whichever of several racers wins).
@MainActor
private final class ResumeOnce {
    private var continuation: CheckedContinuation<Void, any Error>?

    init(_ continuation: CheckedContinuation<Void, any Error>) {
        self.continuation = continuation
    }

    func resume(with result: Result<Void, any Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}
