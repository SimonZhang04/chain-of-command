import Foundation
import Testing
@testable import ChainOfCommand

@MainActor
@Suite("SimulatedRangingService")
struct SimulatedRangingServiceTests {
    private func service(_ local: String, seed: UInt64 = 42, sigma: Double = 0.05) -> SimulatedRangingService {
        SimulatedRangingService(localPlayerID: local, seed: seed, noiseSigmaMeters: sigma, timeScale: 0)
    }

    @Test("σ = 0 → distances equal the chord length 2·0.8·sin(π·|i−j|/n)", arguments: [4, 5, 6, 9, 16])
    func noiselessChordLengths(playerCount: Int) async throws {
        let roster = (0..<playerCount).map { "p\(String(format: "%02d", $0))" }
        for (i, local) in roster.enumerated() {
            let sim = service(local, sigma: 0)
            _ = try await sim.prepare(peers: roster)
            let result = await sim.measure(for: .seconds(2))
            #expect(result.supported)
            for (j, peer) in roster.enumerated() where j != i {
                let expected = 2 * 0.8 * sin(Double.pi * Double(abs(i - j)) / Double(playerCount))
                let measured = try #require(result.measurements[peer])
                #expect(abs(measured.medianMeters - expected) < 1e-12)
            }
        }
    }

    @Test("Matches the architecture §8 worked examples")
    func workedExamples() {
        func chord(_ k: Int, _ n: Int) -> Double {
            SimulatedRangingService.chordLength(indexDistance: k, playerCount: n, radius: 0.8)
        }
        #expect(abs(chord(1, 4) - 1.1314) < 1e-4)
        #expect(abs(chord(2, 4) - 1.6000) < 1e-4)
        #expect(abs(chord(1, 5) - 0.9405) < 1e-4)
        #expect(abs(chord(2, 5) - 1.5217) < 1e-4)
        #expect(abs(chord(1, 6) - 0.8000) < 1e-4)
        #expect(abs(chord(2, 6) - 1.3856) < 1e-4)
        #expect(abs(chord(3, 6) - 1.6000) < 1e-4)
    }

    @Test("Deterministic for a fixed seed; different seeds differ")
    func deterministic() async throws {
        let peers = ["b", "c", "d", "e"]
        func run(seed: UInt64) async throws -> (tokens: [String: Data], first: RangingResult, second: RangingResult) {
            let sim = service("a", seed: seed)
            let tokens = try await sim.prepare(peers: peers)
            return (tokens, await sim.measure(for: .seconds(2)), await sim.measure(for: .seconds(2)))
        }
        let a = try await run(seed: 7)
        let b = try await run(seed: 7)
        let c = try await run(seed: 8)
        #expect(a.first == b.first)
        #expect(a.second == b.second)
        #expect(a.tokens == b.tokens)
        #expect(a.first != a.second, "Successive windows draw fresh noise")
        #expect(a.first != c.first)
    }

    @Test("Same seed → identical output across many instances, regardless of peer order")
    func deterministicAcrossInstances() async throws {
        // Regression: peers were iterated in Set order, which Swift seeds per
        // instance, so equal seeds could assign random draws to different peers.
        let peers = (0..<9).map { "peer-\($0)" }
        var outputs: [([String: Data], RangingResult)] = []
        for i in 0..<20 {
            let sim = service("local", seed: 99)
            let order = i.isMultiple(of: 2) ? peers : peers.reversed()
            let tokens = try await sim.prepare(peers: order)
            outputs.append((tokens, await sim.measure(for: .seconds(1))))
        }
        for output in outputs.dropFirst() {
            #expect(output.0 == outputs[0].0)
            #expect(output.1 == outputs[0].1)
        }
    }

    @Test("Every prepared peer gets ~10 samples, without needing its token")
    func everyPeerMeasured() async throws {
        let sim = service("local")
        let tokens = try await sim.prepare(peers: ["x", "y", "z", "local", "x"])
        #expect(Set(tokens.keys) == ["x", "y", "z"])
        #expect(tokens.values.allSatisfy { $0.count == 32 })

        let result = await sim.measure(for: .seconds(2))
        #expect(Set(result.measurements.keys) == ["x", "y", "z"])
        #expect(result.measurements.values.allSatisfy { $0.sampleCount == 10 })
        // Noise σ = 0.05 around chords ≥ 0.8·√2 for n = 4: medians stay well positive.
        #expect(result.measurements.values.allSatisfy { $0.medianMeters > 0.9 })
    }

    @Test("Two phones agree on the true distance between them")
    func symmetricGeometry() async throws {
        let roster = ["a", "b", "c", "d", "e"]
        let a = service("a", sigma: 0), d = service("d", sigma: 0)
        _ = try await a.prepare(peers: roster)
        _ = try await d.prepare(peers: roster)
        #expect(a.trueDistance(to: "d") == d.trueDistance(to: "a"))
    }

    @Test("receiveToken rejects unknown peers; stop clears peers")
    func tokensAndStop() async throws {
        let sim = service("a")
        _ = try await sim.prepare(peers: ["b"])
        try sim.receiveToken(Data([1]), from: "b")
        #expect(throws: RangingError.self) { try sim.receiveToken(Data([1]), from: "zzz") }

        sim.stop()
        #expect(await sim.measure(for: .zero).measurements.isEmpty)
    }

    @Test("IDs sort byte-wise by UTF-8, like Go's sort.Strings")
    func byteWiseSort() {
        // Uppercase sorts before lowercase byte-wise; duplicates collapse.
        #expect(sortedPlayerIDs(["b", "a", "B", "a", "é", "e"]) == ["B", "a", "b", "e", "é"])
    }

    @Test("Gaussian noise has roughly zero mean and unit variance")
    func gaussian() {
        var rng = SeededRandomNumberGenerator(seed: 1)
        let samples = (0..<20_000).map { _ in rng.nextGaussian() }
        let mean = samples.reduce(0, +) / Double(samples.count)
        let variance = samples.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(samples.count)
        #expect(abs(mean) < 0.03)
        #expect(abs(variance - 1) < 0.05)
    }
}
