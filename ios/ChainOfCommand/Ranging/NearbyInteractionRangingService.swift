import Foundation
import NearbyInteraction

/// Real UWB ranging with Apple's NearbyInteraction framework.
///
/// One `NISession` per peer, each with its own discovery token (architecture §7).
/// Only distance is used, never direction or camera assistance.
///
/// ## Concurrent session limit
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
/// A full table (`MAX_PLAYERS` up to 16) needs up to 15 sessions per phone, far
/// beyond those numbers, and a pair only ranges while **both** phones run that
/// pair's session. So when a room has more peers than ``maxConcurrentSessions``,
/// every phone follows the same deterministic ``RangingSchedule``: the window
/// is split into slots, and in each slot a phone runs at most
/// `maxConcurrentSessions` sessions and pauses the rest. Paused sessions keep
/// their tokens, so no re-exchange is needed. With the default of 3, rooms of
/// up to 4 players range every pair for the whole window.
///
/// Unverified on hardware, tracked in #19: the real limit on current iPhones,
/// whether paused sessions count against it, and how quickly a resumed session
/// produces its first distance.
@MainActor
final class NearbyInteractionRangingService: RangingService {
    /// Conservative default from the iPhone 12 reports above. Every phone in a
    /// room must use the same value, or their schedules won't line up.
    static let defaultMaxConcurrentSessions = 3

    typealias Sleep = @MainActor (Duration) async -> Void

    let localPlayerID: String
    let isSupported: Bool
    let maxConcurrentSessions: Int

    private let makeSession: @MainActor () -> any NISessionProtocol
    private let sleep: Sleep

    private struct Peer {
        let session: any NISessionProtocol
        var peerToken: Data?
        var isRunning = false
        var failure: RangingError?
    }

    private var peers: [String: Peer] = [:]
    private var schedule: RangingSchedule?
    /// Peers that should be running right now (per the schedule).
    private var activePeers: Set<String> = []
    private var samples: [String: [Double]] = [:]
    private var isMeasuring = false
    private(set) var permissionDenied = false

    init(
        localPlayerID: String,
        isSupported: Bool = NISession.deviceCapabilities.supportsPreciseDistanceMeasurement,
        maxConcurrentSessions: Int = defaultMaxConcurrentSessions,
        makeSession: @escaping @MainActor () -> any NISessionProtocol = { LiveNISession() },
        sleep: @escaping Sleep = { try? await Task.sleep(for: $0) }
    ) {
        precondition(maxConcurrentSessions >= 1)
        self.localPlayerID = localPlayerID
        self.isSupported = isSupported
        self.maxConcurrentSessions = maxConcurrentSessions
        self.makeSession = makeSession
        self.sleep = sleep
    }

    // MARK: RangingService

    func prepare(peers peerIDs: [String]) async throws -> [String: Data] {
        guard isSupported else { throw RangingError.unsupported }
        guard !permissionDenied else { throw RangingError.permissionDenied }
        stop()

        let ids = Set(peerIDs).subtracting([localPlayerID])
        let schedule = RangingSchedule(players: ids.union([localPlayerID]), maxConcurrentSessions: maxConcurrentSessions)
        self.schedule = schedule
        // Without batching, every session runs as soon as its token arrives.
        activePeers = schedule.slotCount <= 1 ? ids : []

        var tokens: [String: Data] = [:]
        for id in ids {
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
        if activePeers.contains(peer) {
            try start(peer)
        }
    }

    func measure(for window: Duration) async -> RangingResult {
        guard isSupported, !permissionDenied else { return .unsupported }
        guard let schedule, !peers.isEmpty else {
            return RangingResult(supported: true, measurements: [:])
        }

        samples = [:]
        isMeasuring = true
        let slotDuration = schedule.slotDuration(for: window)
        for slot in 0..<schedule.slotCount {
            if schedule.slotCount > 1 {
                setActivePeers(schedule.partners(of: localPlayerID, inSlot: slot))
            }
            await sleep(slotDuration)
            if permissionDenied || Task.isCancelled { break }
        }
        isMeasuring = false
        if schedule.slotCount > 1 {
            // Free the radio between measurements; the next measure resumes per schedule.
            setActivePeers([])
        }

        guard !permissionDenied else { return .unsupported }
        return RangingResult(supported: true, measurements: MedianAggregator.measurements(from: samples))
    }

    func stop() {
        for state in peers.values {
            state.session.eventHandler = nil
            state.session.invalidate()
        }
        peers = [:]
        schedule = nil
        activePeers = []
        samples = [:]
        isMeasuring = false
    }

    // MARK: Internals

    /// The schedule in use, exposed for tests and diagnostics.
    var currentSchedule: RangingSchedule? { schedule }

    /// The failure recorded for a peer's session, if any.
    func failure(for peer: String) -> RangingError? {
        peers[peer]?.failure
    }

    private func setActivePeers(_ newActive: Set<String>) {
        activePeers = newActive
        for id in peers.keys {
            if newActive.contains(id) {
                try? start(id)
            } else {
                pause(id)
            }
        }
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
            state.failure = .sessionFailed("Could not run session with \(id): \(error)")
            peers[id] = state
            throw state.failure!
        }
    }

    private func pause(_ id: String) {
        guard var state = peers[id], state.isRunning else { return }
        state.session.pause()
        state.isRunning = false
        peers[id] = state
    }

    private func handle(_ event: NISessionEvent, from id: String) {
        guard var state = peers[id] else { return }
        switch event {
        case .distance(let meters):
            if isMeasuring {
                samples[id, default: []].append(Double(meters))
            }
        case .peerRemoved:
            // Keep the samples collected so far. Mark not running so the next
            // slot boundary (or token) can run it again.
            state.isRunning = false
            peers[id] = state
        case .suspended:
            state.isRunning = false
            peers[id] = state
        case .suspensionEnded:
            // A suspended session must be re-run with its configuration.
            if activePeers.contains(id) {
                try? start(id)
            }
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
