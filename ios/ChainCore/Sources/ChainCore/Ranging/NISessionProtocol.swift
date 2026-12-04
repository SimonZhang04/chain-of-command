import Foundation

/// What one peer session reports back, distilled from `NISessionDelegate`.
public enum NISessionEvent: Equatable, Sendable {
    /// `NINearbyObject.distance` from `session(_:didUpdate:)`.
    case distance(Float)
    /// `session(_:didRemove:reason:)`. The peer went away or timed out.
    case peerRemoved
    case suspended
    case suspensionEnded
    /// `session(_:didInvalidateWith:)`. The session (and its token) is dead.
    case invalidated(NISessionFailure)
}

/// Why a session was invalidated. The app maps `NIError` codes onto this
/// (NearbyInteraction isn't available on macOS, where these tests run).
public enum NISessionFailure: Equatable, Sendable {
    case userDidNotAllow
    case activeSessionsLimitExceeded
    case other(String)
}

/// The slice of `NISession` the ranging service uses, so its logic can be
/// unit-tested with fakes. Tokens cross this boundary as serialized `Data`,
/// because tests can't construct an `NIDiscoveryToken`. The app's
/// `LiveNISession` is the real implementation.
@MainActor
public protocol NISessionProtocol: AnyObject {
    /// This session's discovery token, serialized for the server relay.
    var discoveryTokenData: Data? { get }
    var eventHandler: (@MainActor (NISessionEvent) -> Void)? { get set }
    /// Runs (or resumes) ranging with the peer whose serialized token is given.
    func run(peerTokenData: Data) throws
    /// Pauses ranging. The session and its token stay valid; `run` resumes.
    func pause()
    /// Ends the session permanently.
    func invalidate()
}
