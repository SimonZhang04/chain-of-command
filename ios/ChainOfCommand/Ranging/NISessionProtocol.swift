import Foundation
import NearbyInteraction

/// What one peer session reports back, distilled from `NISessionDelegate`.
enum NISessionEvent: Equatable, Sendable {
    /// `NINearbyObject.distance` from `session(_:didUpdate:)`.
    case distance(Float)
    /// `session(_:didRemove:reason:)`. The peer went away or timed out.
    case peerRemoved
    case suspended
    case suspensionEnded
    /// `session(_:didInvalidateWith:)`. The session (and its token) is dead.
    case invalidated(NISessionFailure)
}

enum NISessionFailure: Equatable, Sendable {
    case userDidNotAllow
    case activeSessionsLimitExceeded
    case other(String)

    init(error: any Error) {
        switch (error as? NIError)?.code {
        case .userDidNotAllow?: self = .userDidNotAllow
        case .activeSessionsLimitExceeded?: self = .activeSessionsLimitExceeded
        default: self = .other(String(describing: error))
        }
    }
}

/// The slice of `NISession` the ranging service uses, so its logic can be
/// unit-tested with fakes. Tokens cross this boundary as serialized `Data`,
/// because tests can't construct an `NIDiscoveryToken`.
@MainActor
protocol NISessionProtocol: AnyObject {
    /// This session's discovery token, serialized with ``NIDiscoveryTokenCodec``.
    var discoveryTokenData: Data? { get }
    var eventHandler: (@MainActor (NISessionEvent) -> Void)? { get set }
    /// Runs (or resumes) ranging with the peer whose serialized token is given.
    func run(peerTokenData: Data) throws
    /// Pauses ranging. The session and its token stay valid; `run` resumes.
    func pause()
    /// Ends the session permanently.
    func invalidate()
}

/// Serializes `NIDiscoveryToken`s for the server relay (architecture §7).
enum NIDiscoveryTokenCodec {
    enum CodecError: Error, Equatable {
        case undecodable
    }

    static func encode(_ token: NIDiscoveryToken) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    static func decode(_ data: Data) throws -> NIDiscoveryToken {
        guard let token = try NSKeyedUnarchiver.unarchivedObject(ofClass: NIDiscoveryToken.self, from: data) else {
            throw CodecError.undecodable
        }
        return token
    }
}

/// `NISessionProtocol` backed by a real `NISession`. Delegate callbacks arrive
/// on the main queue (the default when `delegateQueue` is nil).
@MainActor
final class LiveNISession: NSObject, NISessionProtocol {
    private let session = NISession()
    var eventHandler: (@MainActor (NISessionEvent) -> Void)?

    override init() {
        super.init()
        session.delegate = self
    }

    var discoveryTokenData: Data? {
        guard let token = session.discoveryToken else { return nil }
        return try? NIDiscoveryTokenCodec.encode(token)
    }

    func run(peerTokenData: Data) throws {
        let token = try NIDiscoveryTokenCodec.decode(peerTokenData)
        session.run(NINearbyPeerConfiguration(peerToken: token))
    }

    func pause() {
        session.pause()
    }

    func invalidate() {
        session.invalidate()
    }
}

extension LiveNISession: @preconcurrency NISessionDelegate {
    func session(_ session: NISession, didUpdate nearbyObjects: [NINearbyObject]) {
        // A peer session tracks exactly one object. Distance only: direction is
        // unreliable with phones lying flat (architecture §6).
        for object in nearbyObjects {
            if let distance = object.distance {
                eventHandler?(.distance(distance))
            }
        }
    }

    func session(_ session: NISession, didRemove nearbyObjects: [NINearbyObject], reason: NINearbyObject.RemovalReason) {
        eventHandler?(.peerRemoved)
    }

    func sessionWasSuspended(_ session: NISession) {
        eventHandler?(.suspended)
    }

    func sessionSuspensionEnded(_ session: NISession) {
        eventHandler?(.suspensionEnded)
    }

    func session(_ session: NISession, didInvalidateWith error: any Error) {
        eventHandler?(.invalidated(NISessionFailure(error: error)))
    }
}
