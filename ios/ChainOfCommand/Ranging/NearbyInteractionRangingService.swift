import Foundation
import NearbyInteraction

/// Real UWB ranging with Apple's NearbyInteraction framework.
///
/// One `NISession` per peer, each with its own discovery token (architecture §7).
/// Only distance is used, never direction or camera assistance. Every session
/// runs as soon as its peer's token arrives, for the whole measurement window.
///
/// ## Concurrent session limit (open question, #28)
///
/// Apple does **not** publish a maximum number of concurrent `NISession`s. The
/// `NIError.Code.activeSessionsLimitExceeded` docs say only that the maximum
/// "may vary across device type and platform", and an Apple engineer on the
/// Developer Forums (thread 700295) says "the number of simultaneous sessions is
/// not limitless. The limit may vary depending on the devices and iOS versions."
/// The only concrete numbers are third-party reports:
/// - iPhone 11: 2 concurrent sessions (forum thread 692392, 2021).
/// - iPhone 12 / 12 mini / 12 Pro on iOS 14.8–15.0: 4 phones with 3 sessions
///   each worked; adding a 5th phone (a 4th session each) failed with
///   `activeSessionsLimitExceeded` (same thread).
///
/// A full table (`MAX_PLAYERS` up to 16) needs up to 15 sessions per phone.
/// The real limit on current iPhones is being measured in #28 before anything
/// designs around it, so this service deliberately does **not** batch sessions.
/// If a phone exceeds its limit, the affected sessions are invalidated with
/// `activeSessionsLimitExceeded`. Those peers are recorded as failed and get no
/// measurement, while every other peer is still measured.
@MainActor
final class NearbyInteractionRangingService: RangingService {
    typealias Sleep = @MainActor (Duration) async -> Void

    let localPlayerID: String
    let isSupported: Bool

    private let makeSession: @MainActor () -> any NISessionProtocol
    private let sleep: Sleep

    private struct Peer {
        let session: any NISessionProtocol
        var peerToken: Data?
        var isRunning = false
        var failure: RangingError?
    }

    private var peers: [String: Peer] = [:]
    private var samples: [String: [Double]] = [:]
    private var isMeasuring = false
    private(set) var permissionDenied = false

    init(
        localPlayerID: String,
        isSupported: Bool = NISession.deviceCapabilities.supportsPreciseDistanceMeasurement,
        makeSession: @escaping @MainActor () -> any NISessionProtocol = { LiveNISession() },
        sleep: @escaping Sleep = { try? await Task.sleep(for: $0) }
    ) {
        self.localPlayerID = localPlayerID
        self.isSupported = isSupported
        self.makeSession = makeSession
        self.sleep = sleep
    }

    // MARK: RangingService

    func prepare(peers peerIDs: [String]) async throws -> [String: Data] {
        guard isSupported else { throw RangingError.unsupported }
        guard !permissionDenied else { throw RangingError.permissionDenied }
        stop()

        var tokens: [String: Data] = [:]
        for id in Set(peerIDs).subtracting([localPlayerID]) {
            let session = makeSession()
            session.eventHandler = { [weak self] event in
                self?.handle(event, from: id)
            }
            guard let token = session.discoveryTokenData else {
                session.invalidate()
                stop()
                throw RangingError.sessionFailed("No discovery token for session with \(id)")
            }
            peers[id] = Peer(session: session)
            tokens[id] = token
        }
        return tokens
    }

    func receiveToken(_ token: Data, from peer: String) throws {
        guard isSupported else { throw RangingError.unsupported }
        guard !permissionDenied else { throw RangingError.permissionDenied }
        guard var state = peers[peer] else {
            throw RangingError.sessionFailed("No session prepared for peer \(peer)")
        }
        if let failure = state.failure { throw failure }
        state.peerToken = token
        peers[peer] = state
        try start(peer)
    }

    func measure(for window: Duration) async -> RangingResult {
        guard isSupported, !permissionDenied else { return .unsupported }

        samples = [:]
        isMeasuring = true
        await sleep(window)
        isMeasuring = false

        guard !permissionDenied else { return .unsupported }
        return RangingResult(supported: true, measurements: MedianAggregator.measurements(from: samples))
    }

    func stop() {
        for state in peers.values {
            state.session.eventHandler = nil
            state.session.invalidate()
        }
        peers = [:]
        samples = [:]
        isMeasuring = false
    }

    // MARK: Internals

    /// The failure recorded for a peer's session, if any.
    func failure(for peer: String) -> RangingError? {
        peers[peer]?.failure
    }

    /// Runs a peer's session if it has the peer's token, isn't running, and hasn't failed.
    private func start(_ id: String) throws {
        guard var state = peers[id], state.failure == nil, !state.isRunning,
              let token = state.peerToken else { return }
        do {
            try state.session.run(peerTokenData: token)
            state.isRunning = true
            peers[id] = state
        } catch {
            let failure = RangingError.sessionFailed("Could not run session with \(id): \(error)")
            state.failure = failure
            peers[id] = state
            throw failure
        }
    }

    private func handle(_ event: NISessionEvent, from id: String) {
        guard var state = peers[id] else { return }
        switch event {
        case .distance(let meters):
            if isMeasuring {
                samples[id, default: []].append(Double(meters))
            }
        case .peerRemoved:
            // Keep the samples collected so far.
            state.isRunning = false
            peers[id] = state
        case .suspended:
            state.isRunning = false
            peers[id] = state
        case .suspensionEnded:
            // A suspended session must be re-run with its configuration.
            try? start(id)
        case .invalidated(let failure):
            state.isRunning = false
            switch failure {
            case .userDidNotAllow:
                state.failure = .permissionDenied
                permissionDenied = true
            case .activeSessionsLimitExceeded:
                state.failure = .sessionFailed("activeSessionsLimitExceeded")
            case .other(let description):
                state.failure = .sessionFailed(description)
            }
            peers[id] = state
        }
    }
}
