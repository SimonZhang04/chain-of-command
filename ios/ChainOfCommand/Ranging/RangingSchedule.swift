import Foundation

/// Sorts player IDs by byte-wise comparison of their UTF-8 encodings
/// (architecture §8), matching Go's `sort.Strings`.
func sortedPlayerIDs<S: Sequence<String>>(_ ids: S) -> [String] {
    Array(Set(ids)).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
}

/// A deterministic plan for which pairs range during which part of the window,
/// so no phone runs more than `maxConcurrentSessions` NearbyInteraction sessions
/// at once.
///
/// Why: a pair can only range while **both** phones run that pair's session, and
/// iPhones cap concurrent `NISession`s at a small, undocumented number (see
/// ``NearbyInteractionRangingService``). With a full table (up to 15 peers) not
/// every pair can run at once, so every phone must follow the *same* schedule.
/// Each phone builds it locally from the same roster, so no coordination
/// messages are needed.
///
/// Construction: the circle method splits all pairs into rounds in which every
/// player is in at most one pair (n−1 rounds for even n, n for odd n, with a bye).
/// Consecutive groups of `maxConcurrentSessions` rounds form one **slot**. So in
/// any slot a player ranges with at most `maxConcurrentSessions` peers, and every
/// pair ranges in exactly one slot. The window is split evenly across slots.
struct RangingSchedule: Equatable, Sendable {
    /// Sorted roster (local player included).
    let players: [String]
    let maxConcurrentSessions: Int
    /// `slots[s]` lists each player's partners during slot `s`.
    let slots: [[String: Set<String>]]

    init(players: some Sequence<String>, maxConcurrentSessions: Int) {
        precondition(maxConcurrentSessions >= 1, "maxConcurrentSessions must be at least 1")
        let sorted = sortedPlayerIDs(players)
        self.players = sorted
        self.maxConcurrentSessions = maxConcurrentSessions

        let rounds = Self.roundRobinRounds(sorted)
        var slots: [[String: Set<String>]] = []
        for start in stride(from: 0, to: rounds.count, by: maxConcurrentSessions) {
            var partners: [String: Set<String>] = [:]
            for round in rounds[start..<min(start + maxConcurrentSessions, rounds.count)] {
                for (a, b) in round {
                    partners[a, default: []].insert(b)
                    partners[b, default: []].insert(a)
                }
            }
            slots.append(partners)
        }
        self.slots = slots
    }

    var slotCount: Int { slots.count }

    /// Who `player` ranges with in slot `slot`.
    func partners(of player: String, inSlot slot: Int) -> Set<String> {
        slots[slot][player] ?? []
    }

    /// The window divided evenly across slots (whole window if there is one slot or none).
    func slotDuration(for window: Duration) -> Duration {
        window / max(slotCount, 1)
    }

    /// Circle-method round robin: a list of rounds, each a list of disjoint pairs.
    static func roundRobinRounds(_ players: [String]) -> [[(String, String)]] {
        guard players.count >= 2 else { return [] }
        // Pad odd rosters with a bye (nil): whoever meets the bye sits out that round.
        var ring: [String?] = players
        if !ring.count.isMultiple(of: 2) { ring.append(nil) }
        let m = ring.count

        var rounds: [[(String, String)]] = []
        for r in 0..<(m - 1) {
            // Fix ring[0]; rotate the rest by r.
            let rest = Array(ring[1...])
            let rotated = [ring[0]] + (0..<(m - 1)).map { rest[($0 + r) % (m - 1)] }
            var pairs: [(String, String)] = []
            for i in 0..<(m / 2) {
                if let a = rotated[i], let b = rotated[m - 1 - i] {
                    pairs.append((a, b))
                }
            }
            rounds.append(pairs)
        }
        return rounds
    }
}
