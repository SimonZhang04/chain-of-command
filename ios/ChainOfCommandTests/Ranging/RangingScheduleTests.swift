import Foundation
import Testing
@testable import ChainOfCommand

@Suite("RangingSchedule")
struct RangingScheduleTests {
    private static func roster(_ n: Int) -> [String] {
        (0..<n).map { String(format: "player-%02d", $0) }
    }

    @Test("Every pair ranges in exactly one slot, and no player exceeds the session cap",
          arguments: Array(2...16), [1, 2, 3, 4])
    func coverageAndCap(playerCount: Int, cap: Int) {
        let players = Self.roster(playerCount)
        let schedule = RangingSchedule(players: players, maxConcurrentSessions: cap)

        var pairSlots: [Set<String>: Int] = [:]
        for slot in 0..<schedule.slotCount {
            for player in players {
                let partners = schedule.partners(of: player, inSlot: slot)
                #expect(partners.count <= cap)
                #expect(!partners.contains(player))
                for partner in partners {
                    // Symmetric: both phones run the pair's session in the same slot.
                    #expect(schedule.partners(of: partner, inSlot: slot).contains(player))
                    if player < partner { pairSlots[[player, partner], default: 0] += 1 }
                }
            }
        }
        #expect(pairSlots.count == playerCount * (playerCount - 1) / 2)
        #expect(pairSlots.values.allSatisfy { $0 == 1 })
    }

    @Test("Slot count is ceil(rounds / cap); no batching when peers ≤ cap")
    func slotCount() {
        // Even n → n−1 rounds; odd n → n rounds (one bye per round).
        #expect(RangingSchedule(players: Self.roster(4), maxConcurrentSessions: 3).slotCount == 1)
        #expect(RangingSchedule(players: Self.roster(3), maxConcurrentSessions: 3).slotCount == 1)
        #expect(RangingSchedule(players: Self.roster(5), maxConcurrentSessions: 3).slotCount == 2)
        #expect(RangingSchedule(players: Self.roster(10), maxConcurrentSessions: 3).slotCount == 3)
        #expect(RangingSchedule(players: Self.roster(16), maxConcurrentSessions: 3).slotCount == 5)
        #expect(RangingSchedule(players: Self.roster(1), maxConcurrentSessions: 3).slotCount == 0)
    }

    @Test("Same roster in any order → identical schedule")
    func deterministic() {
        let players = Self.roster(9)
        let a = RangingSchedule(players: players, maxConcurrentSessions: 3)
        let b = RangingSchedule(players: players.reversed() + [players[0]], maxConcurrentSessions: 3)
        #expect(a == b)
    }

    @Test("Window splits evenly across slots")
    func slotDuration() {
        let schedule = RangingSchedule(players: Self.roster(10), maxConcurrentSessions: 3)
        #expect(schedule.slotDuration(for: .seconds(6)) == .seconds(2))
        #expect(RangingSchedule(players: [], maxConcurrentSessions: 3).slotDuration(for: .seconds(2)) == .seconds(2))
    }

    @Test("IDs sort byte-wise by UTF-8, like Go's sort.Strings")
    func byteWiseSort() {
        // Uppercase sorts before lowercase byte-wise; duplicates collapse.
        #expect(sortedPlayerIDs(["b", "a", "B", "a", "é", "e"]) == ["B", "a", "b", "e", "é"])
    }
}
