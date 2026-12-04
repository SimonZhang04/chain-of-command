import Foundation

/// Measures distances from this phone to the other players' phones.
///
/// Lifecycle, per detection attempt:
/// 1. ``prepare(peers:)`` creates one session per peer and returns this phone's
///    token for each peer, to be relayed through the server (`ni_token`, #17).
/// 2. ``receiveToken(_:from:)`` supplies each peer's token for *its* session
///    dedicated to us.
/// 3. ``measure(for:)`` samples for the attempt's window and returns per-peer
///    medians. It does not stop sessions, so it can be called repeatedly
///    (Milestone 2 needs continuous ranging).
/// 4. ``stop()`` invalidates everything.
///
/// The protocol is `@MainActor` (a deliberate change from the issue's sketch):
/// its caller, the game session store, is main-actor UI state, and the
/// NearbyInteraction delegate callbacks are delivered on the main queue. Keeping
/// everything on one actor makes the per-peer sample buffers thread-safe
/// without locks.
@MainActor
protocol RangingService: AnyObject {
    /// Whether this backend can range on this device right now.
    var isSupported: Bool { get }

    /// Creates one session per peer and returns the local token (serialized) to send to each peer.
    /// `peers` must be the full room roster minus the local player, and the same
    /// set on every phone (the NearbyInteraction batching schedule is derived from it).
    /// Throws ``RangingError/unsupported`` on a device that can't range.
    func prepare(peers: [String]) async throws -> [String: Data]

    /// Supplies a peer's token for its session dedicated to us; starts ranging with that peer
    /// (immediately, or in its scheduled slot when sessions must be batched).
    func receiveToken(_ token: Data, from peer: String) throws

    /// Collects samples for `window`, returns per-peer median distances. Does not stop sessions.
    func measure(for window: Duration) async -> RangingResult

    /// Invalidates all sessions.
    func stop()
}

struct RangingResult: Sendable, Equatable {
    /// `false` if the device has no UWB or the user denied Nearby Interaction.
    /// Reported to the server as `supported: false` (architecture §7).
    let supported: Bool
    /// Keyed by peer player ID. Peers with no valid samples are absent.
    let measurements: [String: PeerMeasurement]

    static let unsupported = RangingResult(supported: false, measurements: [:])
}

struct PeerMeasurement: Sendable, Equatable {
    let medianMeters: Double
    let sampleCount: Int
}

enum RangingError: Error, Equatable {
    case permissionDenied
    case unsupported
    case sessionFailed(String)
}
