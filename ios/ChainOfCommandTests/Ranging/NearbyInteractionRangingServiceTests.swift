import Foundation
import NearbyInteraction
import Testing
@testable import ChainOfCommand

/// Stand-in for `NISession`. Its token is `"token-<n>"` so tests can map a
/// prepared peer back to its session.
@MainActor
final class FakeNISession: NISessionProtocol {
    let discoveryTokenData: Data?
    var eventHandler: (@MainActor (NISessionEvent) -> Void)?
    private(set) var runTokens: [Data] = []
    private(set) var pauseCount = 0
    private(set) var isRunning = false
    private(set) var isInvalidated = false
    var runError: (any Error)?

    init(index: Int, hasToken: Bool = true) {
        discoveryTokenData = hasToken ? Data("token-\(index)".utf8) : nil
    }

    func run(peerTokenData: Data) throws {
        if let runError { throw runError }
        runTokens.append(peerTokenData)
        isRunning = true
    }

    func pause() {
        pauseCount += 1
        isRunning = false
    }

    func invalidate() {
        isInvalidated = true
        isRunning = false
    }

    func emit(_ event: NISessionEvent) {
        eventHandler?(event)
    }
}

@MainActor
final class FakeSessionFactory {
    private(set) var sessions: [FakeNISession] = []
    var withoutTokens = false

    func make() -> any NISessionProtocol {
        let session = FakeNISession(index: sessions.count, hasToken: !withoutTokens)
        sessions.append(session)
        return session
    }

    /// The session whose local token was handed out for `peer`.
    func session(for peer: String, in tokens: [String: Data]) -> FakeNISession {
        sessions.first { $0.discoveryTokenData == tokens[peer] }!
    }
}

@MainActor
@Suite("NearbyInteractionRangingService")
struct NearbyInteractionRangingServiceTests {
    let factory = FakeSessionFactory()

    /// `onSleep` runs once per slot, standing in for time passing while sessions range.
    func makeService(
        local: String = "a",
        isSupported: Bool = true,
        maxConcurrentSessions: Int = 3,
        onSleep: @escaping @MainActor (Duration) async -> Void = { _ in }
    ) -> NearbyInteractionRangingService {
        NearbyInteractionRangingService(
            localPlayerID: local,
            isSupported: isSupported,
            maxConcurrentSessions: maxConcurrentSessions,
            makeSession: { [factory] in factory.make() },
            sleep: onSleep
        )
    }

    private func peerToken(_ peer: String) -> Data { Data("from-\(peer)".utf8) }

    @Test("prepare creates one session per peer, each with its own token")
    func oneSessionPerPeer() async throws {
        let service = makeService()
        let tokens = try await service.prepare(peers: ["b", "c", "d", "a", "c"])

        #expect(Set(tokens.keys) == ["b", "c", "d"], "Local player and duplicates excluded")
        #expect(factory.sessions.count == 3)
        #expect(Set(tokens.values).count == 3)
        #expect(Set(tokens.values) == Set(factory.sessions.compactMap(\.discoveryTokenData)))
    }

    @Test("receiveToken runs the right session with the peer's token")
    func receiveTokenRunsRightSession() async throws {
        let service = makeService()
        let tokens = try await service.prepare(peers: ["b", "c"])

        try service.receiveToken(peerToken("c"), from: "c")

        let c = factory.session(for: "c", in: tokens)
        let b = factory.session(for: "b", in: tokens)
        #expect(c.runTokens == [peerToken("c")])
        #expect(c.isRunning)
        #expect(b.runTokens.isEmpty)
        #expect(throws: RangingError.sessionFailed("No session prepared for peer zzz")) {
            try service.receiveToken(Data(), from: "zzz")
        }
    }

    @Test("Samples aggregate per peer; only samples inside the window count")
    func aggregatesPerPeer() async throws {
        var tokens: [String: Data] = [:]
        let service = makeService(onSleep: { [factory] _ in
            for value: Float in [1.0, 1.2, 1.1] { factory.session(for: "b", in: tokens).emit(.distance(value)) }
            for value: Float in [2.0, 2.4] { factory.session(for: "c", in: tokens).emit(.distance(value)) }
        })
        tokens = try await service.prepare(peers: ["b", "c", "d"])
        for peer in ["b", "c", "d"] { try service.receiveToken(peerToken(peer), from: peer) }

        factory.session(for: "b", in: tokens).emit(.distance(99)) // before the window: ignored
        let result = await service.measure(for: .seconds(2))
        factory.session(for: "b", in: tokens).emit(.distance(99)) // after the window: ignored

        #expect(result.supported)
        #expect(result.measurements["b"] == PeerMeasurement(medianMeters: Double(Float(1.1)), sampleCount: 3))
        #expect(result.measurements["c"] == PeerMeasurement(medianMeters: (Double(Float(2.0)) + Double(Float(2.4))) / 2, sampleCount: 2))
        #expect(result.measurements["d"] == nil, "No samples → no measurement")
        #expect(factory.sessions.allSatisfy { $0.isRunning }, "measure does not stop sessions")
    }

    @Test("userDidNotAllow → permissionDenied and supported:false")
    func permissionDenied() async throws {
        let service = makeService()
        let tokens = try await service.prepare(peers: ["b", "c"])
        try service.receiveToken(peerToken("b"), from: "b")

        factory.session(for: "b", in: tokens).emit(.invalidated(.userDidNotAllow))

        #expect(service.permissionDenied)
        #expect(service.failure(for: "b") == .permissionDenied)
        #expect(await service.measure(for: .seconds(2)) == .unsupported)
        #expect(throws: RangingError.permissionDenied) { try service.receiveToken(peerToken("c"), from: "c") }
        await #expect(throws: RangingError.permissionDenied) { _ = try await service.prepare(peers: ["b"]) }
    }

    @Test("Permission denied mid-window → supported:false")
    func permissionDeniedDuringWindow() async throws {
        var tokens: [String: Data] = [:]
        let service = makeService(onSleep: { [factory] _ in
            factory.session(for: "b", in: tokens).emit(.distance(1))
            factory.session(for: "b", in: tokens).emit(.invalidated(.userDidNotAllow))
        })
        tokens = try await service.prepare(peers: ["b"])
        try service.receiveToken(peerToken("b"), from: "b")
        #expect(await service.measure(for: .seconds(2)) == .unsupported)
    }

    @Test("Unsupported device → prepare throws, measure returns supported:false with no measurements")
    func unsupported() async throws {
        let service = makeService(isSupported: false)
        #expect(!service.isSupported)
        await #expect(throws: RangingError.unsupported) { _ = try await service.prepare(peers: ["b"]) }
        #expect(throws: RangingError.unsupported) { try service.receiveToken(Data(), from: "b") }
        let result = await service.measure(for: .seconds(2))
        #expect(result == RangingResult(supported: false, measurements: [:]))
        #expect(factory.sessions.isEmpty)
    }

    @Test("stop() invalidates every session")
    func stopInvalidatesAll() async throws {
        let service = makeService()
        _ = try await service.prepare(peers: ["b", "c", "d"])
        try service.receiveToken(peerToken("b"), from: "b")

        service.stop()

        #expect(factory.sessions.count == 3)
        #expect(factory.sessions.allSatisfy { $0.isInvalidated })
        #expect(throws: RangingError.self) { try service.receiveToken(peerToken("c"), from: "c") }
    }

    @Test("A new prepare invalidates the previous attempt's sessions")
    func reprepareInvalidatesOld() async throws {
        let service = makeService()
        _ = try await service.prepare(peers: ["b", "c"])
        let old = factory.sessions
        _ = try await service.prepare(peers: ["b", "c"])
        #expect(old.allSatisfy { $0.isInvalidated })
        #expect(factory.sessions.count == 4)
    }

    @Test("Suspension end re-runs the configuration; peer removal keeps samples")
    func suspensionAndRemoval() async throws {
        var tokens: [String: Data] = [:]
        let service = makeService(onSleep: { [factory] _ in
            let b = factory.session(for: "b", in: tokens)
            b.emit(.distance(1.5))
            b.emit(.peerRemoved)
            b.emit(.distance(1.7)) // a straggler after removal still counts
        })
        tokens = try await service.prepare(peers: ["b"])
        try service.receiveToken(peerToken("b"), from: "b")
        let b = factory.session(for: "b", in: tokens)

        b.emit(.suspended)
        b.emit(.suspensionEnded)
        #expect(b.runTokens == [peerToken("b"), peerToken("b")], "Re-run after suspension")

        let result = await service.measure(for: .seconds(1))
        #expect(result.measurements["b"]?.sampleCount == 2)
    }

    @Test("Session limit or run failure on one peer doesn't affect the others")
    func perPeerFailure() async throws {
        var tokens: [String: Data] = [:]
        let service = makeService(onSleep: { [factory] _ in
            factory.session(for: "b", in: tokens).emit(.distance(1))
        })
        tokens = try await service.prepare(peers: ["b", "c", "d"])
        try service.receiveToken(peerToken("b"), from: "b")
        try service.receiveToken(peerToken("c"), from: "c")
        factory.session(for: "c", in: tokens).emit(.invalidated(.activeSessionsLimitExceeded))
        factory.session(for: "d", in: tokens).runError = NIDiscoveryTokenCodec.CodecError.undecodable
        #expect(throws: RangingError.self) { try service.receiveToken(Data([0]), from: "d") }

        #expect(service.failure(for: "c") == .sessionFailed("activeSessionsLimitExceeded"))
        #expect(throws: RangingError.sessionFailed("activeSessionsLimitExceeded")) {
            try service.receiveToken(peerToken("c"), from: "c")
        }
        let result = await service.measure(for: .seconds(1))
        #expect(result.supported)
        #expect(Set(result.measurements.keys) == ["b"])
    }

    @Test("A session without a discovery token fails prepare and cleans up")
    func missingToken() async throws {
        factory.withoutTokens = true
        let service = makeService()
        await #expect(throws: RangingError.self) { _ = try await service.prepare(peers: ["b", "c"]) }
        #expect(factory.sessions.allSatisfy { $0.isInvalidated })
    }

    @Test("More peers than the cap → sessions run in scheduled batches, never above the cap")
    func batching() async throws {
        let roster = ["a", "b", "c", "d", "e", "f", "g"] // 6 peers, cap 2 → batching
        var tokens: [String: Data] = [:]
        var slotsSeen: [Set<String>] = []
        let service = makeService(maxConcurrentSessions: 2, onSleep: { [factory] _ in
            let running = Set(roster.dropFirst().filter { factory.session(for: $0, in: tokens).isRunning })
            slotsSeen.append(running)
            for peer in running { factory.session(for: peer, in: tokens).emit(.distance(1)) }
        })
        tokens = try await service.prepare(peers: roster)
        let schedule = try #require(service.currentSchedule)
        #expect(schedule.slotCount > 1)

        for peer in roster.dropFirst() { try service.receiveToken(peerToken(peer), from: peer) }
        #expect(factory.sessions.allSatisfy { !$0.isRunning }, "Batched sessions wait for their slot")

        let result = await service.measure(for: .seconds(3))

        #expect(slotsSeen.count == schedule.slotCount)
        for (slot, running) in slotsSeen.enumerated() {
            #expect(running.count <= 2)
            #expect(running == schedule.partners(of: "a", inSlot: slot))
        }
        #expect(Set(result.measurements.keys) == Set(roster.dropFirst()), "Every peer gets a slot")
        #expect(factory.sessions.allSatisfy { !$0.isRunning }, "Paused between measurements")
        #expect(factory.sessions.allSatisfy { !$0.isInvalidated }, "Pausing keeps tokens valid")
    }

    @Test("Slot sleeps split the window evenly")
    func slotDurations() async throws {
        var durations: [Duration] = []
        let roster = (0..<10).map { "p\($0)" }
        let service = makeService(local: "p0", onSleep: { durations.append($0) })
        _ = try await service.prepare(peers: roster)
        _ = await service.measure(for: .seconds(6))
        #expect(durations == [.seconds(2), .seconds(2), .seconds(2)])
    }

    @Test("NIError codes map to session failures")
    func errorMapping() {
        func nsError(_ code: NIError.Code) -> NSError {
            NSError(domain: NIErrorDomain, code: code.rawValue)
        }
        #expect(NISessionFailure(error: nsError(.userDidNotAllow)) == .userDidNotAllow)
        #expect(NISessionFailure(error: nsError(.activeSessionsLimitExceeded)) == .activeSessionsLimitExceeded)
        if case .other = NISessionFailure(error: nsError(.resourceUsageTimeout)) {} else {
            Issue.record("Other NIErrors map to .other")
        }
        if case .other = NISessionFailure(error: URLError(.timedOut)) {} else {
            Issue.record("Non-NI errors map to .other")
        }
    }
}

@Suite("NIDiscoveryTokenCodec")
struct NIDiscoveryTokenCodecTests {
    /// Verified: the iOS 26.2 Simulator returns a real token even though
    /// `supportsPreciseDistanceMeasurement` is false, so this round trip runs in
    /// CI. The skip guards environments where no token is issued.
    static func makeLiveToken() -> NIDiscoveryToken? {
        NISession().discoveryToken
    }

    @Test("Round-trips a live NIDiscoveryToken",
          .enabled(if: makeLiveToken() != nil, "Skipped: NIDiscoveryToken can't be created without UWB hardware (e.g. in the Simulator)"))
    func roundTrip() throws {
        let token = try #require(Self.makeLiveToken())
        let data = try NIDiscoveryTokenCodec.encode(token)
        #expect(try NIDiscoveryTokenCodec.decode(data) == token)
    }

    @Test("Rejects bytes that aren't an archived token")
    func rejectsGarbage() {
        #expect(throws: (any Error).self) { try NIDiscoveryTokenCodec.decode(Data("not a token".utf8)) }
        #expect(throws: (any Error).self) {
            try NIDiscoveryTokenCodec.decode(NSKeyedArchiver.archivedData(withRootObject: "a string", requiringSecureCoding: true))
        }
    }
}
