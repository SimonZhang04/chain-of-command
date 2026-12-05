import Foundation

/// The debug screen's view of the last finished detection attempt: every
/// pair of players with the distance each side measured, and what each
/// player reported. Built from `DetectionState.reports` (PROTOCOL.md §4.4.1),
/// which the server sends only once an attempt is complete or failed.
public struct DetectionDiagnostics: Equatable, Sendable {
    public struct Player: Equatable, Sendable, Identifiable {
        public enum Report: Equatable, Sendable {
            /// Reported with `supported: true`; `peers` measurements accepted.
            case measured(peers: Int)
            /// Reported `supported: false` (no UWB, or permission denied).
            case unsupported
            /// Sent no report for the attempt.
            case none
        }

        public let id: String
        public let name: String
        public let report: Report
    }

    /// One unordered pair. Each direction is what that player measured.
    public struct Pair: Equatable, Sendable, Identifiable {
        public struct Reading: Equatable, Sendable {
            public let meters: Double
            public let samples: Int
        }

        public let first: Player
        public let second: Player
        public let firstToSecond: Reading?
        public let secondToFirst: Reading?

        public var id: String { first.id + "|" + second.id }

        /// Mean of the directions measured, or nil when neither was.
        public var meters: Double? {
            let values = [firstToSecond, secondToFirst].compactMap { $0?.meters }
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
    }

    public let attemptId: Int
    public let status: DetectionStatus
    /// In the room's player order (join order).
    public let players: [Player]
    /// Every unordered pair, in player order.
    public let pairs: [Pair]

    public var missingPairs: Int { pairs.filter { $0.meters == nil }.count }

    /// Nil until an attempt has finished with reports.
    public init?(room: RoomState) {
        guard let detection = room.seating?.detection, let reports = detection.reports else { return nil }
        let byPlayer = Dictionary(reports.map { ($0.playerId, $0) }, uniquingKeysWith: { first, _ in first })

        let players = room.players.map { info -> Player in
            let report: Player.Report = switch byPlayer[info.id] {
            case nil: .none
            case let r? where !r.supported: .unsupported
            case let r?: .measured(peers: r.measurements.count)
            }
            return Player(id: info.id, name: info.username, report: report)
        }

        func reading(from a: String, to b: String) -> Pair.Reading? {
            guard let report = byPlayer[a], report.supported,
                  let m = report.measurements.first(where: { $0.peerId == b }) else { return nil }
            return Pair.Reading(meters: m.distanceMeters, samples: m.sampleCount)
        }

        var pairs: [Pair] = []
        for i in players.indices {
            for j in players.indices where j > i {
                let a = players[i], b = players[j]
                pairs.append(Pair(
                    first: a, second: b,
                    firstToSecond: reading(from: a.id, to: b.id),
                    secondToFirst: reading(from: b.id, to: a.id)
                ))
            }
        }

        self.attemptId = detection.attemptId
        self.status = detection.status
        self.players = players
        self.pairs = pairs
    }
}
