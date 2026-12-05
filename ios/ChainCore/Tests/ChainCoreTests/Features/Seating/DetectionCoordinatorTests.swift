import Foundation
import Testing
@testable import ChainCore

/// A `RangingService` that records calls and can hold `prepare`/`measure`
/// open until the test releases them.
@MainActor
final class SpyRangingService: RangingService {
    var isSupported = true
    var prepareError: (any Error)?
    var holdPrepare = false
    var holdMeasure = false
    var result = RangingResult(supported: true, measurements: [:])

    private(set) var preparedPeers: [String]?
    private(set) var received: [(peer: String, token: Data)] = []
    private(set) var measuredWindow: Duration?
    private(set) var stopCount = 0
    private var prepareGate: CheckedContinuation<Void, Never>?
    private var measureGate: CheckedContinuation<Void, Never>?

    var isHoldingPrepare: Bool { prepareGate != nil }
    var isHoldingMeasure: Bool { measureGate != nil }

    func prepare(peers: [String]) async throws -> [String: Data] {
        preparedPeers = peers
        if holdPrepare { await withCheckedContinuation { prepareGate = $0 } }
        if let prepareError { throw prepareError }
        return Dictionary(uniqueKeysWithValues: peers.map { ($0, Data("token-for-\($0)".utf8)) })
    }

    func receiveToken(_ token: Data, from peer: String) throws {
        received.append((peer, token))
    }

    func measure(for window: Duration) async -> RangingResult {
        measuredWindow = window
        if holdMeasure { await withCheckedContinuation { measureGate = $0 } }
        return result
    }

    func stop() { stopCount += 1 }

    func releasePrepare() { prepareGate?.resume(); prepareGate = nil }
    func releaseMeasure() { measureGate?.resume(); measureGate = nil }
}

@MainActor
@Suite("DetectionCoordinator", .timeLimit(.minutes(1)))
struct DetectionCoordinatorTests {
    private let connection = FakeServerConnection()
    /// Every ranging service the coordinator asked for, in order.
    private let services = ServiceLog()

    @MainActor
    final class ServiceLog {
        var made: [any RangingService] = []
        var next: () -> any RangingService = { SpyRangingService() }
        var spies: [SpyRangingService] { made.compactMap { $0 as? SpyRangingService } }
    }

    static let players = [
        PlayerInfo(id: "h", username: "Alice", isHost: true, connected: true),
        PlayerInfo(id: "b", username: "Bob", isHost: false, connected: true),
        PlayerInfo(id: "c", username: "Cara", isHost: false, connected: true),
    ]

    static func room(
        version: Int, phase: Phase = .seating, players: [PlayerInfo] = players,
        detection: DetectionState = .init(status: .pending, attemptId: 0, windowMs: 2000)
    ) -> RoomState {
        RoomState(code: "KXQT", version: version, phase: phase, hostPlayerId: "h", minPlayers: 2, maxPlayers: 10,
                  players: players,
                  seating: phase == .lobby ? nil : SeatingState(order: players.map(\.id), readyPlayerIds: [], detection: detection))
    }

    static func detecting(_ attempt: Int, windowMs: Int = 2000) -> DetectionState {
        .init(status: .detecting, attemptId: attempt, windowMs: windowMs)
    }

    /// A connected session in `room` as `me`, with a coordinator attached.
    func setUp(room: RoomState = room(version: 1), me: String = "h") async -> (GameSession, DetectionCoordinator) {
        let session = GameSession(
            makeConnection: { [connection] in connection },
            serverURL: { URL(string: "ws://localhost:8080/ws")! },
            sleep: { _ in })
        await session.host(username: "Alice")
        let coordinator = DetectionCoordinator(session: session) { [services] _ in
            let service = services.next()
            services.made.append(service)
            return service
        }
        session.handle(TestRooms.joined(room, as: me))
        return (session, coordinator)
    }

    var tokensSent: [ClientMessage.ClientNIToken] {
        connection.sentMessages.compactMap { if case .niToken(let t) = $0 { t } else { nil } }
    }

    var reportsSent: [ClientMessage.RangingReport] {
        connection.sentMessages.compactMap { if case .rangingReport(let r) = $0 { r } else { nil } }
    }

    var readyCount: Int {
        connection.sentMessages.filter { $0 == .seatingReady }.count
    }

    /// Lets queued main-actor work run until `condition` holds.
    func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<1000 where !condition() { await Task.yield() }
    }

    func token(_ attempt: Int, from peer: String) -> ServerMessage {
        .niToken(.init(attemptId: attempt, fromPlayerId: peer, token: Data("from-\(peer)".utf8).base64EncodedString()))
    }

    // MARK: seating_ready

    @Test("seating_ready is sent exactly once per entry into the seating phase")
    func readyOncePerEntry() async {
        let (session, coordinator) = await setUp()
        await coordinator.seatingScreenAppeared()
        await coordinator.seatingScreenAppeared() // e.g. back from the paused screen
        #expect(readyCount == 1)

        // Leave and come back into seating: a new entry sends it again.
        session.handle(.roomClosed(.init(reason: .hostLeft)))
        await coordinator.seatingScreenAppeared()
        #expect(readyCount == 1)
        session.handle(TestRooms.joined(Self.room(version: 5), as: "h"))
        await coordinator.seatingScreenAppeared()
        #expect(readyCount == 2)
    }

    @Test("No seating_ready outside the seating phase")
    func noReadyInLobby() async {
        let (_, coordinator) = await setUp(room: Self.room(version: 1, phase: .lobby))
        await coordinator.seatingScreenAppeared()
        #expect(readyCount == 0)
    }

    // MARK: A full attempt

    @Test("A detecting attempt sends one token per other connected player, then exactly one report (simulated backend)")
    func fullAttemptSimulated() async throws {
        services.next = { SimulatedRangingService(localPlayerID: "h", seed: 7, timeScale: 0) }
        let (session, coordinator) = await setUp()
        session.handle(.roomState(Self.room(version: 2, detection: Self.detecting(1))))
        await coordinator.activeTask?.value

        #expect(tokensSent.map(\.toPlayerId).sorted() == ["b", "c"]) // none to self
        #expect(tokensSent.allSatisfy { $0.attemptId == 1 && Data(base64Encoded: $0.token) != nil })
        #expect(reportsSent.count == 1)
        let report = try #require(reportsSent.first)
        #expect(report.attemptId == 1)
        #expect(report.supported)
        #expect(report.measurements.map(\.peerId) == ["b", "c"])
        #expect(report.measurements.allSatisfy { $0.sampleCount == SimulatedRangingService.defaultSamplesPerWindow })
        // Three players on the 0.8 m circle: every chord is 2·0.8·sin(π/3) ≈ 1.386 m.
        #expect(report.measurements.allSatisfy { abs($0.distanceMeters - 1.386) < 0.1 })
        #expect(coordinator.activeAttemptId == nil)

        // A repeat snapshot of the same attempt doesn't start it again.
        session.handle(.roomState(Self.room(version: 3, detection: Self.detecting(1))))
        await coordinator.activeTask?.value
        #expect(reportsSent.count == 1)
    }

    @Test("Uses the attempt's window and stops ranging after reporting")
    func usesWindowAndStops() async throws {
        let (session, coordinator) = await setUp()
        session.handle(.roomState(Self.room(version: 2, detection: Self.detecting(1, windowMs: 1500))))
        await coordinator.activeTask?.value
        let spy = try #require(services.spies.first)
        #expect(spy.measuredWindow == .milliseconds(1500))
        #expect(spy.stopCount >= 1)
        #expect(spy.preparedPeers == ["b", "c"])
    }

    @Test("Peers with no samples are omitted from the report")
    func omitsEmptyPeers() {
        let result = RangingResult(supported: true, measurements: [
            "c": PeerMeasurement(medianMeters: 1.2, sampleCount: 4),
            "b": PeerMeasurement(medianMeters: 0.9, sampleCount: 0),
            "a": PeerMeasurement(medianMeters: 1.0, sampleCount: 2),
        ])
        #expect(DetectionCoordinator.measurements(from: result) == [
            Measurement(peerId: "a", distanceMeters: 1.0, sampleCount: 2),
            Measurement(peerId: "c", distanceMeters: 1.2, sampleCount: 4),
        ])
    }

    // MARK: Tokens

    @Test("Tokens arriving before prepare finishes are delivered after it; other attempts' tokens are ignored")
    func buffersEarlyTokens() async throws {
        let spy = SpyRangingService()
        spy.holdPrepare = true
        spy.holdMeasure = true
        services.next = { spy }
        let (session, coordinator) = await setUp()
        session.handle(.roomState(Self.room(version: 2, detection: Self.detecting(1))))
        await waitUntil { spy.isHoldingPrepare }

        session.handle(token(1, from: "b"))
        session.handle(token(2, from: "c")) // wrong attempt
        session.handle(token(0, from: "b")) // wrong attempt
        #expect(spy.received.isEmpty)

        spy.releasePrepare()
        await waitUntil { spy.isHoldingMeasure }
        #expect(spy.received.map(\.peer) == ["b"]) // the buffered one, delivered after prepare
        session.handle(token(1, from: "c")) // while measuring: straight through
        #expect(spy.received.map(\.peer) == ["b", "c"])
        spy.releaseMeasure()
        await coordinator.activeTask?.value
        await waitUntil { !reportsSent.isEmpty }

        #expect(spy.received.map(\.peer) == ["b", "c"])
        #expect(spy.received.first?.token == Data("from-b".utf8))
        #expect(reportsSent.count == 1)
    }

    // MARK: Cancellation

    @Test("A new attempt mid-flight cancels the old one: stop() is called and no report is sent for it")
    func newAttemptCancelsOld() async throws {
        services.next = {
            let spy = SpyRangingService()
            spy.holdMeasure = true
            return spy
        }
        let (session, coordinator) = await setUp()
        session.handle(.roomState(Self.room(version: 2, detection: Self.detecting(1))))
        await waitUntil { services.spies.first?.isHoldingMeasure == true }
        let first = try #require(services.spies.first)

        session.handle(.roomState(Self.room(version: 3, detection: Self.detecting(2))))
        #expect(first.stopCount == 1)
        #expect(coordinator.activeAttemptId == 2)

        first.releaseMeasure() // the old measure returns late
        await waitUntil { services.spies.count == 2 && services.spies[1].isHoldingMeasure }
        services.spies[1].releaseMeasure()
        await coordinator.activeTask?.value
        await waitUntil { !reportsSent.isEmpty }

        #expect(reportsSent.map(\.attemptId) == [2])
    }

    @Test("An attempt that ends on the server before this phone reports is dropped without a report")
    func serverEndsAttempt() async throws {
        let spy = SpyRangingService()
        spy.holdMeasure = true
        services.next = { spy }
        let (session, coordinator) = await setUp()
        session.handle(.roomState(Self.room(version: 2, detection: Self.detecting(1))))
        await waitUntil { spy.isHoldingMeasure }

        session.handle(.roomState(Self.room(version: 3, detection: .init(status: .complete, attemptId: 1, windowMs: 2000, missingPairs: 1))))
        #expect(spy.stopCount == 1)
        #expect(coordinator.activeAttemptId == nil)
        spy.releaseMeasure()
        for _ in 0..<50 { await Task.yield() }
        #expect(reportsSent.isEmpty)
    }

    // MARK: Unsupported

    @Test("An unsupported device reports supported:false immediately and shows a notice")
    func unsupportedDevice() async throws {
        services.next = {
            let spy = SpyRangingService()
            spy.isSupported = false
            return spy
        }
        let (session, coordinator) = await setUp()
        session.handle(.roomState(Self.room(version: 2, detection: Self.detecting(1))))
        await coordinator.activeTask?.value

        #expect(tokensSent.isEmpty)
        #expect(reportsSent == [.init(attemptId: 1, supported: false, measurements: [])])
        #expect(coordinator.notice == .unsupported)
        #expect(services.spies.first?.preparedPeers == nil)
    }

    @Test("Permission denied reports supported:false immediately and shows the Settings notice",
          arguments: [RangingError.permissionDenied, RangingError.unsupported])
    func prepareThrows(error: RangingError) async throws {
        services.next = {
            let spy = SpyRangingService()
            spy.prepareError = error
            return spy
        }
        let (session, coordinator) = await setUp()
        session.handle(.roomState(Self.room(version: 2, detection: Self.detecting(1))))
        await coordinator.activeTask?.value

        #expect(tokensSent.isEmpty)
        #expect(reportsSent == [.init(attemptId: 1, supported: false, measurements: [])])
        #expect(coordinator.notice == (error == .permissionDenied ? .permissionDenied : .unsupported))
        #expect(coordinator.notice?.offersSettingsLink == (error == .permissionDenied))

        coordinator.dismissNotice()
        #expect(coordinator.notice == nil)
    }

    // MARK: Leaving, pausing, resuming

    @Test("Leaving the seating phase stops ranging and sends nothing more")
    func leavingStops() async throws {
        let spy = SpyRangingService()
        spy.holdMeasure = true
        services.next = { spy }
        let (session, coordinator) = await setUp()
        session.handle(.roomState(Self.room(version: 2, detection: Self.detecting(1))))
        await waitUntil { spy.isHoldingMeasure }

        await session.leave()
        #expect(spy.stopCount == 1)
        #expect(coordinator.activeAttemptId == nil)
        spy.releaseMeasure()
        for _ in 0..<50 { await Task.yield() }
        #expect(reportsSent.isEmpty)
    }

    @Test("A pause stops ranging; when it ends, an unreported attempt still detecting is rejoined from scratch")
    func pauseThenRejoin() async throws {
        services.next = {
            let spy = SpyRangingService()
            spy.holdMeasure = true
            return spy
        }
        let (session, coordinator) = await setUp()
        session.handle(.roomState(Self.room(version: 2, detection: Self.detecting(1))))
        await waitUntil { services.spies.first?.isHoldingMeasure == true }
        let first = try #require(services.spies.first)
        #expect(tokensSent.count == 2)

        // Bob drops: the game pauses.
        var paused = Self.players
        paused[1].connected = false
        session.handle(.roomState(Self.room(version: 3, players: paused, detection: Self.detecting(1))))
        #expect(first.stopCount == 1)
        #expect(coordinator.activeAttemptId == nil)

        // Bob resumes and attempt 1 is still running: rejoin it.
        session.handle(.roomState(Self.room(version: 4, detection: Self.detecting(1))))
        #expect(coordinator.activeAttemptId == 1)
        await waitUntil { services.spies.count == 2 && services.spies[1].isHoldingMeasure }
        #expect(tokensSent.count == 4) // tokens re-sent to both peers
        first.releaseMeasure()
        services.spies[1].releaseMeasure()
        await coordinator.activeTask?.value
        await waitUntil { !reportsSent.isEmpty }
        #expect(reportsSent.map(\.attemptId) == [1])
    }

    @Test("An attempt already reported is not restarted after a pause")
    func reportedAttemptNotRestarted() async throws {
        let (session, coordinator) = await setUp()
        session.handle(.roomState(Self.room(version: 2, detection: Self.detecting(1))))
        await coordinator.activeTask?.value
        #expect(reportsSent.count == 1)

        var paused = Self.players
        paused[2].connected = false
        session.handle(.roomState(Self.room(version: 3, players: paused, detection: Self.detecting(1))))
        session.handle(.roomState(Self.room(version: 4, detection: Self.detecting(1))))
        #expect(coordinator.activeAttemptId == nil)
        #expect(services.made.count == 1)
    }

    @Test("Resuming on a new socket (room_joined) restarts an unreported attempt instead of continuing it")
    func resumeRestarts() async throws {
        services.next = {
            let spy = SpyRangingService()
            spy.holdMeasure = true
            return spy
        }
        let (session, coordinator) = await setUp()
        session.handle(.roomState(Self.room(version: 2, detection: Self.detecting(1))))
        await waitUntil { services.spies.first?.isHoldingMeasure == true }
        let first = try #require(services.spies.first)

        session.handle(TestRooms.joined(Self.room(version: 5, detection: Self.detecting(1)), as: "h"))
        #expect(first.stopCount == 1)
        #expect(coordinator.activeAttemptId == 1)
        await waitUntil { services.spies.count == 2 && services.spies[1].isHoldingMeasure }
        first.releaseMeasure()
        services.spies[1].releaseMeasure()
        await coordinator.activeTask?.value
        await waitUntil { !reportsSent.isEmpty }
        #expect(reportsSent.map(\.attemptId) == [1])
    }

    @Test("Nothing runs while the game is paused, even if an attempt is detecting")
    func nothingWhilePaused() async {
        var paused = Self.players
        paused[1].connected = false
        let (_, coordinator) = await setUp(room: Self.room(version: 1, players: paused, detection: Self.detecting(1)))
        #expect(coordinator.activeAttemptId == nil)
        #expect(services.made.isEmpty)
    }
}
