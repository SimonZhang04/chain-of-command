import Foundation

/// One received WebSocket frame.
public enum WebSocketFrame: Sendable, Equatable {
    case text(String)
    case binary(Data)
}

/// The raw socket under ``WebSocketServerConnection``, abstracted so the
/// connection logic can be unit-tested with a fake.
public protocol WebSocketTransport: Sendable {
    /// Opens the socket and returns once the server has answered (or throws).
    func open() async throws
    func send(text: String) async throws
    /// Waits for the next frame. Throws when the socket closes or fails.
    func receive() async throws -> WebSocketFrame
    /// Sends a ping and waits for the pong.
    func sendPing() async throws
    /// Closes the socket. Any pending `receive()` throws.
    func close() async
}

/// `WebSocketTransport` backed by `URLSessionWebSocketTask`.
public final class URLSessionWebSocketTransport: WebSocketTransport {
    /// PROTOCOL.md §1: frames are at most 64 KB.
    public static let maximumMessageSize = 64 * 1024

    private let task: URLSessionWebSocketTask

    public init(url: URL, session: URLSession = .shared) {
        task = session.webSocketTask(with: url)
        task.maximumMessageSize = Self.maximumMessageSize
    }

    public func open() async throws {
        task.resume()
        // `resume()` doesn't report when the handshake completes; a ping's pong
        // only arrives once the socket is actually open.
        try await sendPing()
    }

    public func send(text: String) async throws {
        try await task.send(.string(text))
    }

    public func receive() async throws -> WebSocketFrame {
        switch try await task.receive() {
        case .string(let text): return .text(text)
        case .data(let data): return .binary(data)
        @unknown default: return .binary(Data())
        }
    }

    public func sendPing() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            task.sendPing { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    public func close() async {
        task.cancel(with: .normalClosure, reason: nil)
    }
}
