import Foundation
import Observation
import os

/// Runs this phone's side of seat detection (#17). It watches the session's
/// room and, for each detection attempt the server starts, exchanges
/// NearbyInteraction tokens through the server, measures for the attempt's
/// window, and sends one `ranging_report` (PROTOCOL.md §8).
///
/// It lives beside `GameSession` for the app's lifetime, not inside the
/// seating screen, because the screen is replaced by the waiting screen while
/// the game is paused and detection has to react to that.
///
/// Per attempt:
/// 1. A snapshot shows `detection.status == detecting` with an attempt this
///    phone hasn't reported → `prepare(peers:)` for every other connected
///    player, and send each its `ni_token`.
/// 2. Each `ni_token` for that attempt → `receiveToken`. Tokens that arrive
///    before `prepare` finishes are buffered; tokens for other attempts are
///    ignored.
/// 3. `measure(for: windowMs)` → `ranging_report` → `stop()`.
///
/// Pauses and reconnects (#40/#41): while paused, the server rejects tokens
/// and reports, so ranging stops. When the pause ends, or this phone resumes
/// its seat (`room_joined`), an attempt that is still `detecting` and that
/// this phone hasn't reported is **rejoined from scratch**: every phone sees
/// the same pause, so they all prepare again and re-exchange tokens together.
/// A report is only ever sent for the attempt it measured.
@MainActor
@Observable
public final class DetectionCoordinator {
    /// A non-blocking notice for the seating screen.
    public enum Notice: Equatable, Sendable {
        /// The user denied Nearby Interaction.
        case permissionDenied
        /// This iPhone has no UWB.
        case unsupported

        public var message: String {
            switch self {
            case .permissionDenied: "Allow Nearby Interaction in Settings to help detect seats."
            case .unsupported: "This iPhone can't measure distance; other phones will still detect you."
            }
        }

        /// Whether to offer a link to the app's page in Settings.
        public var offersSettingsLink: Bool { self == .permissionDenied }
    }

    /// Shown on the seating screen until dismissed or the phase ends.
    public private(set) var notice: Notice?

    @ObservationIgnored private let session: GameSession
    @ObservationIgnored private let makeRangingService: @MainActor (String) -> any RangingService
    @ObservationIgnored private let logger = Logger(subsystem: "com.chainofcommand.app", category: "Detection")

    /// Whether the session is currently in the seating phase. Leaving the
    /// phase resets everything below.
    @ObservationIgnored private var inSeating = false
    /// `seating_ready` is sent at most once per entry into the phase.
    @ObservationIgnored private var sentReady = false
    /// Attempts this phone reported (or that ended before it could), which
    /// must never be started again.
    @ObservationIgnored private var finishedAttempts: Set<Int> = []
    @ObservationIgnored private var active: Attempt?

    /// One attempt in progress on this phone.
    @MainActor
    private final class Attempt {
        let id: Int
        let ranging: any RangingService
        let peers: [String]
        let startedAt = ContinuousClock.now
        var task: Task<Void, Never>?
        /// `prepare` finished: incoming tokens go straight to the service.
        var prepared = false
        /// Tokens that arrived before `prepare` finished, in arrival order.
        var bufferedTokens: [(peer: String, token: Data)] = []

        init(id: Int, ranging: any RangingService, peers: [String]) {
            self.id = id
            self.ranging = ranging
            self.peers = peers
        }
    }

    /// Hooks into `session` (its `niTokenHandler` and `roomChangeHandler`).
    /// `makeRangingService` builds a fresh service for the local player ID,
    /// once per attempt.
    public init(session: GameSession, makeRangingService: @escaping @MainActor (String) -> any RangingService) {
        self.session = session
        self.makeRangingService = makeRangingService
        session.niTokenHandler = { [weak self] token in self?.receive(token) }
        session.roomChangeHandler = { [weak self] change in self?.roomChanged(change) }
        roomChanged(.updated)
    }

    /// Call when the seating screen appears. Sends `seating_ready` once per
    /// entry into the seating phase (the host's ready count, PROTOCOL.md §7.5).
    public func seatingScreenAppeared() async {
        guard inSeating, !sentReady else { return }
        sentReady = true
        await session.sendSeatingReady()
    }

    public func dismissNotice() {
        notice = nil
    }

    /// The task running the current attempt, if any. For tests.
    var activeTask: Task<Void, Never>? { active?.task }
    /// The attempt this phone is working on, if any. For tests.
    var activeAttemptId: Int? { active?.id }

    // MARK: Reacting to the room

    private func roomChanged(_ change: GameSession.RoomChange) {
        guard let room = session.room, let me = session.localPlayerId,
              room.phase == .seating, let seating = room.seating else {
            leaveSeating()
            return
        }
        if !inSeating {
            inSeating = true
            sentReady = false
            finishedAttempts = []
        }
        if change == .joined {
            // A resume on a fresh socket: tokens relayed to the old socket
            // are lost, so anything in progress must start over.
            abandonActive(reason: "resumed on a new socket")
        }
        if room.isPaused {
            // The server rejects tokens and reports while paused (§8).
            abandonActive(reason: "game paused")
            return
        }

        let detection = seating.detection
        guard detection.status == .detecting else {
            // The attempt ended (complete, failed, or timed out without us).
            if let active {
                finishedAttempts.insert(active.id)
                abandonActive(reason: "attempt ended on the server")
            }
            return
        }
        if active?.id == detection.attemptId { return }
        if let active {
            finishedAttempts.insert(active.id)
            abandonActive(reason: "superseded by attempt \(detection.attemptId)")
        }
        guard !finishedAttempts.contains(detection.attemptId) else { return }

        let peers = room.players.filter { $0.connected && $0.id != me }.map(\.id)
        start(attemptId: detection.attemptId, windowMs: detection.windowMs, peers: peers, me: me)
    }

    private func leaveSeating() {
        abandonActive(reason: "left the seating phase")
        inSeating = false
        sentReady = false
        finishedAttempts = []
        notice = nil
    }

    // MARK: Running an attempt

    private func start(attemptId: Int, windowMs: Int, peers: [String], me: String) {
        let attempt = Attempt(id: attemptId, ranging: makeRangingService(me), peers: peers)
        active = attempt
        attempt.task = Task { [weak self] in
            await self?.run(attempt, window: .milliseconds(windowMs))
        }
    }

    private func run(_ attempt: Attempt, window: Duration) async {
        let ranging = attempt.ranging
        guard ranging.isSupported else {
            notice = .unsupported
            await reportUnsupported(attempt)
            return
        }

        let tokens: [String: Data]
        do {
            tokens = try await ranging.prepare(peers: attempt.peers)
        } catch RangingError.permissionDenied {
            notice = .permissionDenied
            await reportUnsupported(attempt)
            return
        } catch RangingError.unsupported {
            notice = .unsupported
            await reportUnsupported(attempt)
            return
        } catch {
            // Sessions couldn't be set up; this phone has nothing to measure,
            // but others can still measure it. Report no data.
            logger.error("Attempt \(attempt.id): prepare failed: \(String(describing: error), privacy: .public)")
            tokens = [:]
        }
        guard isCurrent(attempt) else { return }

        for peer in attempt.peers {
            guard let token = tokens[peer] else { continue }
            await session.send(.niToken(.init(attemptId: attempt.id, toPlayerId: peer, tokenData: token)))
            guard isCurrent(attempt) else { return }
        }

        attempt.prepared = true
        let buffered = attempt.bufferedTokens
        attempt.bufferedTokens = []
        for (peer, token) in buffered { deliver(token, from: peer, to: attempt) }

        let result = await ranging.measure(for: window)
        guard isCurrent(attempt) else { return }
        if !result.supported {
            // Permission was revoked during the window.
            notice = .permissionDenied
        }

        let measurements = result.supported ? Self.measurements(from: result) : []
        await finish(attempt, report: .init(attemptId: attempt.id, supported: result.supported, measurements: measurements))
    }

    private func reportUnsupported(_ attempt: Attempt) async {
        guard isCurrent(attempt) else { return }
        await finish(attempt, report: .init(attemptId: attempt.id, supported: false, measurements: []))
    }

    private func finish(_ attempt: Attempt, report: ClientMessage.RangingReport) async {
        finishedAttempts.insert(attempt.id)
        active = nil
        attempt.ranging.stop()
        await session.send(.rangingReport(report))
        let duration = ContinuousClock.now - attempt.startedAt
        let samples = report.measurements.map { "\($0.peerId)=\($0.sampleCount)" }.joined(separator: ", ")
        logger.info("""
            Attempt \(attempt.id) reported: supported=\(report.supported), \
            peers=\(attempt.peers.joined(separator: ","), privacy: .public), \
            samples=[\(samples, privacy: .public)], duration=\(duration, privacy: .public)
            """)
    }

    /// Converts a ranging result to protocol measurements: median distance
    /// and sample count per peer, peers with no samples omitted, sorted by
    /// peer ID so reports are deterministic.
    static func measurements(from result: RangingResult) -> [Measurement] {
        result.measurements
            .filter { $0.value.sampleCount > 0 }
            .sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
            .map { Measurement(peerId: $0.key, distanceMeters: $0.value.medianMeters, sampleCount: $0.value.sampleCount) }
    }

    private func isCurrent(_ attempt: Attempt) -> Bool {
        active === attempt && !Task.isCancelled
    }

    private func abandonActive(reason: String) {
        guard let attempt = active else { return }
        active = nil
        attempt.task?.cancel()
        attempt.ranging.stop()
        logger.info("Attempt \(attempt.id) abandoned: \(reason, privacy: .public)")
    }

    // MARK: Tokens

    private func receive(_ token: ServerMessage.ServerNIToken) {
        guard let attempt = active, attempt.id == token.attemptId, let data = token.tokenData else { return }
        if attempt.prepared {
            deliver(data, from: token.fromPlayerId, to: attempt)
        } else {
            attempt.bufferedTokens.append((token.fromPlayerId, data))
        }
    }

    private func deliver(_ token: Data, from peer: String, to attempt: Attempt) {
        do {
            try attempt.ranging.receiveToken(token, from: peer)
        } catch {
            // E.g. a peer we have no session for (they weren't connected when
            // the attempt started). Nothing to do; the server copes with gaps.
            logger.debug("Attempt \(attempt.id): token from \(peer, privacy: .public) not used: \(String(describing: error), privacy: .public)")
        }
    }
}
