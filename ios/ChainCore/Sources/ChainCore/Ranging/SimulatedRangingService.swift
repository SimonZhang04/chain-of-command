import Foundation

/// Fake ranging for the iOS Simulator, CI, and the Debug "Use simulated ranging"
/// toggle. Implements the normative simulated geometry rule (architecture §8),
/// which the Go bots (#10) also implement, so simulated phones and bots agree:
///
/// - All player IDs (local + peers), sorted byte-wise, sit evenly on a circle of
///   radius `r` (0.8 m). Index `k` of `n` is at `k * 360 / n` degrees.
/// - True distance between sorted indices i and j: `2·r·sin(π·|i−j|/n)`.
/// - Each sample is `max(0, d + N(0, σ²))`, noised independently.
/// - A measurement is the median of ~10 samples. Seeded, so deterministic.
///
/// As the architecture notes, simulation knows the true geometry, so it reports
/// every prepared peer without needing that peer's token.
@MainActor
public final class SimulatedRangingService: RangingService {
    public static let defaultRadiusMeters = 0.8
    public static let defaultNoiseSigmaMeters = 0.05
    public static let defaultSamplesPerWindow = 10

    public let localPlayerID: String
    public let radiusMeters: Double
    public let noiseSigmaMeters: Double
    public let samplesPerWindow: Int

    /// Multiplies the measurement window when sleeping. `0` for instant tests.
    private let timeScale: Double
    private var rng: SeededRandomNumberGenerator
    private var peers: Set<String> = []

    public let isSupported = true

    public init(
        localPlayerID: String,
        seed: UInt64 = UInt64.random(in: .min ... .max),
        radiusMeters: Double = defaultRadiusMeters,
        noiseSigmaMeters: Double = defaultNoiseSigmaMeters,
        samplesPerWindow: Int = defaultSamplesPerWindow,
        timeScale: Double = 1
    ) {
        self.localPlayerID = localPlayerID
        self.rng = SeededRandomNumberGenerator(seed: seed)
        self.radiusMeters = radiusMeters
        self.noiseSigmaMeters = noiseSigmaMeters
        self.samplesPerWindow = samplesPerWindow
        self.timeScale = timeScale
    }

    public func prepare(peers: [String]) async throws -> [String: Data] {
        self.peers = Set(peers).subtracting([localPlayerID])
        var tokens: [String: Data] = [:]
        // Sorted, not Set order: Swift seeds each Set's iteration order per
        // instance, which would hand the same random draws to different peers.
        for peer in sortedPlayerIDs(self.peers) {
            tokens[peer] = Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &rng) })
        }
        return tokens
    }

    public func receiveToken(_ token: Data, from peer: String) throws {
        guard peers.contains(peer) else {
            throw RangingError.sessionFailed("No session prepared for peer \(peer)")
        }
        // Nothing to do: the geometry is known without a real session.
    }

    public func measure(for window: Duration) async -> RangingResult {
        if timeScale > 0 {
            try? await Task.sleep(for: window * timeScale)
        }
        var samples: [String: [Double]] = [:]
        for peer in sortedPlayerIDs(peers) {
            let truth = trueDistance(to: peer)
            samples[peer] = (0..<samplesPerWindow).map { _ in
                max(0, truth + noiseSigmaMeters * rng.nextGaussian())
            }
        }
        return RangingResult(supported: true, measurements: MedianAggregator.measurements(from: samples))
    }

    public func stop() {
        peers = []
    }

    /// Noise-free distance from the local player to `peer` (§8 chord length).
    public func trueDistance(to peer: String) -> Double {
        let roster = sortedPlayerIDs(peers.union([localPlayerID]))
        guard let i = roster.firstIndex(of: localPlayerID),
              let j = roster.firstIndex(of: peer) else { return .nan }
        return Self.chordLength(indexDistance: abs(i - j), playerCount: roster.count, radius: radiusMeters)
    }

    public static func chordLength(indexDistance: Int, playerCount: Int, radius: Double) -> Double {
        2 * radius * sin(Double.pi * Double(indexDistance) / Double(playerCount))
    }
}

/// Sorts player IDs by byte-wise comparison of their UTF-8 encodings
/// (architecture §8), matching Go's `sort.Strings`. Duplicates collapse.
public func sortedPlayerIDs<S: Sequence<String>>(_ ids: S) -> [String] {
    Array(Set(ids)).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
}

/// SplitMix64: small, fast, deterministic for a given seed. Not cryptographic.
public struct SeededRandomNumberGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Standard normal sample (Box–Muller).
    public mutating func nextGaussian() -> Double {
        // u1 in (0, 1] so log(u1) is finite.
        let u1 = 1 - Double.random(in: 0..<1, using: &self)
        let u2 = Double.random(in: 0..<1, using: &self)
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}
