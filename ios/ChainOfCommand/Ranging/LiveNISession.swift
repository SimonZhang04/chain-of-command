import ChainCore
import Foundation
import NearbyInteraction

// iOS-only NearbyInteraction glue. Everything here is a thin adapter over
// Apple's API; the logic it feeds (NearbyInteractionRangingService) lives in
// ChainCore, where it's tested against a fake NISessionProtocol.

extension NISessionFailure {
    init(error: any Error) {
        switch (error as? NIError)?.code {
        case .userDidNotAllow?: self = .userDidNotAllow
        case .activeSessionsLimitExceeded?: self = .activeSessionsLimitExceeded
        default: self = .other(String(describing: error))
        }
    }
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

extension RangingServiceFactory {
    /// The ranging backend for this run: simulated in the Simulator or with the
    /// debug toggle on, NearbyInteraction otherwise (see `backend(...)`).
    @MainActor
    static func make(localPlayerID: String, defaults: UserDefaults = .standard) -> any RangingService {
        switch backend(defaults: defaults, isSimulator: isSimulator, debugToolsEnabled: DebugTools.shared.isEnabled) {
        case .simulated:
            SimulatedRangingService(localPlayerID: localPlayerID)
        case .nearbyInteraction:
            NearbyInteractionRangingService(
                localPlayerID: localPlayerID,
                isSupported: NISession.deviceCapabilities.supportsPreciseDistanceMeasurement,
                makeSession: { LiveNISession() }
            )
        }
    }

    /// Whether real NearbyInteraction ranging will be used on this run: the
    /// NearbyInteraction backend is selected and the device has UWB.
    @MainActor
    static func usesNearbyInteraction(defaults: UserDefaults = .standard) -> Bool {
        backend(defaults: defaults, isSimulator: isSimulator, debugToolsEnabled: DebugTools.shared.isEnabled) == .nearbyInteraction
            && NISession.deviceCapabilities.supportsPreciseDistanceMeasurement
    }

    private static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }
}

extension NearbyInteractionPermission {
    /// Asks with a real `NISession`, unless this run uses simulated ranging
    /// or the device has no UWB (then there is nothing to ask for).
    @MainActor
    static func live() -> NearbyInteractionPermission {
        NearbyInteractionPermission(
            isAvailable: RangingServiceFactory.usesNearbyInteraction(),
            makeSession: { LiveNISession() }
        )
    }
}
