import Foundation
import Testing
@testable import ChainCore

struct DetectionDiagnosticsTests {
    private func room(_ detection: DetectionState, players: [String] = ["a", "b", "c"]) -> RoomState {
        RoomState(
            code: "KXQT", version: 1, phase: .seating, hostPlayerId: players[0],
            minPlayers: 2, maxPlayers: 10,
            players: players.map { PlayerInfo(id: $0, username: $0.uppercased(), isHost: $0 == players[0], connected: true) },
            seating: SeatingState(order: players, readyPlayerIds: [], detection: detection)
        )
    }

    @Test func nilWithoutReports() {
        #expect(DetectionDiagnostics(room: room(DetectionState(status: .detecting, attemptId: 2, windowMs: 2000))) == nil)
        #expect(DetectionDiagnostics(room: room(DetectionState(status: .complete, attemptId: 2, windowMs: 2000, missingPairs: 0))) == nil)
    }

    @Test func listsEveryPairWithBothDirections() throws {
        let d = try #require(DetectionDiagnostics(room: room(DetectionState(
            status: .complete, attemptId: 5, windowMs: 2000, missingPairs: 2,
            reports: [
                DetectionReport(playerId: "a", supported: true, measurements: [
                    Measurement(peerId: "b", distanceMeters: 1.4, sampleCount: 18),
                ]),
                DetectionReport(playerId: "b", supported: true, measurements: [
                    Measurement(peerId: "a", distanceMeters: 1.6, sampleCount: 20),
                ]),
                DetectionReport(playerId: "c", supported: false, measurements: []),
            ]
        ))))

        #expect(d.attemptId == 5)
        #expect(d.status == .complete)
        #expect(d.players.map(\.report) == [.measured(peers: 1), .measured(peers: 1), .unsupported])
        #expect(d.players.map(\.name) == ["A", "B", "C"])
        #expect(d.pairs.map(\.id) == ["a|b", "a|c", "b|c"])

        let ab = d.pairs[0]
        #expect(ab.firstToSecond == .init(meters: 1.4, samples: 18))
        #expect(ab.secondToFirst == .init(meters: 1.6, samples: 20))
        #expect(abs(try #require(ab.meters) - 1.5) < 1e-9)
        #expect(d.pairs[1].meters == nil)
        #expect(d.pairs[2].meters == nil)
        #expect(d.missingPairs == 2)
    }

    @Test func oneDirectionIsEnough() throws {
        let d = try #require(DetectionDiagnostics(room: room(DetectionState(
            status: .complete, attemptId: 1, windowMs: 2000, missingPairs: 0,
            reports: [DetectionReport(playerId: "b", supported: true, measurements: [
                Measurement(peerId: "a", distanceMeters: 2, sampleCount: 3),
            ])]
        ), players: ["a", "b"])))

        #expect(d.pairs.count == 1)
        #expect(d.pairs[0].firstToSecond == nil)
        #expect(d.pairs[0].meters == 2)
        #expect(d.players.map(\.report) == [.none, .measured(peers: 1)])
    }

    @Test func unsupportedReportsContributeNoReadings() throws {
        // supported:false with stray measurements: the server never sends
        // this, but the screen must not show them as readings either.
        let d = try #require(DetectionDiagnostics(room: room(DetectionState(
            status: .failed, attemptId: 1, windowMs: 2000, failureReason: .insufficientData,
            reports: [DetectionReport(playerId: "a", supported: false, measurements: [
                Measurement(peerId: "b", distanceMeters: 2, sampleCount: 3),
            ])]
        ), players: ["a", "b"])))

        #expect(d.pairs[0].meters == nil)
        #expect(d.players[0].report == .unsupported)
    }
}
