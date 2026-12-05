import CoreGraphics
import Foundation
import Testing
@testable import ChainCore

@Suite("RotationMath")
struct RotationMathTests {
    let c = CGPoint(x: 100, y: 100)

    @Test("Quarter-turn drags give ±90°")
    func quarterTurns() {
        let top = CGPoint(x: 100, y: 0), right = CGPoint(x: 200, y: 100)
        let bottom = CGPoint(x: 100, y: 200), left = CGPoint(x: 0, y: 100)
        #expect(abs(RotationMath.delta(from: top, to: right, center: c) - 90) < 1e-9)   // clockwise
        #expect(abs(RotationMath.delta(from: right, to: top, center: c) + 90) < 1e-9)   // anticlockwise
        #expect(abs(RotationMath.delta(from: right, to: bottom, center: c) - 90) < 1e-9)
        #expect(abs(RotationMath.delta(from: left, to: top, center: c) - 90) < 1e-9)
    }

    @Test("Crossing the 180°/−180° line (6 o'clock) gives a small delta, not ~360°")
    func crossesWrap() {
        // Just left of 6 o'clock (≈ +170°... clockwise past it) to just right of it.
        let a = SeatLayout.point(atDegrees: 170, center: c, radius: 50)
        let b = SeatLayout.point(atDegrees: 190, center: c, radius: 50)
        #expect(abs(RotationMath.delta(from: a, to: b, center: c) - 20) < 1e-9)
        #expect(abs(RotationMath.delta(from: b, to: a, center: c) + 20) < 1e-9)
    }

    @Test("Same point, or a point on the centre, gives 0")
    func degenerate() {
        let p = CGPoint(x: 150, y: 80)
        #expect(RotationMath.delta(from: p, to: p, center: c) == 0)
        #expect(RotationMath.delta(from: c, to: p, center: c) == 0)
    }

    @Test("wrapped() maps into (−180, 180]", arguments: [
        (0.0, 0.0), (180.0, 180.0), (-180.0, 180.0), (190.0, -170.0), (-190.0, 170.0), (720.0, 0.0), (359.0, -1.0),
    ])
    func wrapped(input: Double, expected: Double) {
        #expect(abs(RotationMath.wrapped(input) - expected) < 1e-9)
    }
}

@Suite("SeatHitTest")
struct SeatHitTestTests {
    let geometry = SeatingGeometry(size: CGSize(width: 400, height: 400), count: 6)

    func hit(rotation: Double = 0) -> SeatHitTest {
        SeatHitTest(geometry: geometry, count: 6, rotationDegrees: rotation)
    }

    @Test("A point on a dot hits that slot; empty table and far outside hit nothing")
    func slotAt() {
        let test = hit()
        for slot in 0..<6 {
            let p = geometry.seatPoint(slot: slot, count: 6, rotationDegrees: 0)
            #expect(test.slot(at: CGPoint(x: p.x + 5, y: p.y - 5)) == slot)
        }
        #expect(test.slot(at: geometry.center) == nil)
        #expect(test.slot(at: CGPoint(x: 0, y: 0)) == nil)
    }

    @Test("Drops map to the slot under the finger, or none for off-ring and own slot")
    func dropTargets() {
        let test = hit(rotation: 37) // any local rotation
        let slot4 = geometry.seatPoint(slot: 4, count: 6, rotationDegrees: 37)
        #expect(test.dropTarget(for: slot4, draggedSlot: 1) == 4)
        #expect(test.dropTarget(for: CGPoint(x: slot4.x - 10, y: slot4.y + 8), draggedSlot: 1) == 4)
        #expect(test.dropTarget(for: slot4, draggedSlot: 4) == nil) // own slot
        #expect(test.dropTarget(for: geometry.center, draggedSlot: 1) == nil) // middle of the table
        #expect(test.dropTarget(for: CGPoint(x: 399, y: 1), draggedSlot: 1) == nil) // off-ring
    }

    @Test("Hit-testing follows the 0/360 wrap at slot 0")
    func wrapAtSlotZero() {
        let test = hit(rotation: 355)
        let slot0 = geometry.seatPoint(slot: 0, count: 6, rotationDegrees: 355)
        #expect(test.slot(at: slot0) == 0)
        #expect(test.slot(at: CGPoint(x: slot0.x + 12, y: slot0.y)) == 0) // the other side of 12 o'clock
    }
}

@MainActor
@Suite("Seating interactions", .timeLimit(.minutes(1)))
struct SeatingInteractionsViewModelTests {
    private let connection = FakeServerConnection()

    static func players(_ n: Int, disconnected: Set<Int> = []) -> [PlayerInfo] {
        (0..<n).map { PlayerInfo(id: "p\($0)", username: "P\($0)", isHost: $0 == 0, connected: !disconnected.contains($0)) }
    }

    static func room(
        version: Int = 1, players: [PlayerInfo] = players(5), order: [String]? = nil,
        detection: DetectionState = .init(status: .complete, attemptId: 1, windowMs: 2000, missingPairs: 0)
    ) -> RoomState {
        RoomState(code: "KXQT", version: version, phase: .seating, hostPlayerId: "p0", minPlayers: 2, maxPlayers: 10,
                  players: players,
                  seating: SeatingState(order: order ?? players.map(\.id), readyPlayerIds: [], detection: detection))
    }

    func session(_ room: RoomState = room(), me: String = "p0") async -> GameSession {
        let session = GameSession(
            makeConnection: { [connection] in connection },
            serverURL: { URL(string: "ws://localhost:8080/ws")! },
            sleep: { _ in })
        await session.host(username: "x")
        session.handle(TestRooms.joined(room, as: me))
        return session
    }

    /// Messages sent by the view models (every session's create_room dropped).
    var sent: [ClientMessage] {
        connection.sentMessages.filter { if case .createRoom = $0 { false } else { true } }
    }

    @Test("Rotation is local: nothing is sent, and snapshots that change the order keep it")
    func rotationIsLocal() async {
        let s = await session(me: "p2")
        let vm = SeatingViewModel(session: s)
        vm.placeInitialRotationIfNeeded()
        vm.rotate(by: 30)
        vm.rotate(by: -400) // wraps
        let rotation = vm.localRotation
        #expect(rotation >= 0 && rotation < 360)
        #expect(abs(rotation - SeatLayout.normalized(SeatLayout.defaultRotation(localSlot: 2, count: 5) + 30 - 400)) < 1e-9)
        #expect(sent.isEmpty)

        // Swap, mirror and re-detect snapshots: rotation untouched.
        s.handle(.roomState(Self.room(version: 2, order: ["p0", "p3", "p2", "p1", "p4"])))
        s.handle(.roomState(Self.room(version: 3, order: ["p0", "p4", "p1", "p2", "p3"])))
        s.handle(.roomState(Self.room(version: 4, detection: .init(status: .detecting, attemptId: 2, windowMs: 2000))))
        #expect(vm.localRotation == rotation)

        vm.resetRotation()
        #expect(vm.localRotation == SeatLayout.defaultRotation(localSlot: 2, count: 5))
    }

    @Test("After a swap only the two swapped seats change slot, host included")
    func swapMovesOnlyTwo() async {
        let s = await session(me: "p3")
        let vm = SeatingViewModel(session: s)
        let before = Dictionary(uniqueKeysWithValues: vm.seats.map { ($0.id, $0.slot) })
        // The host (p0, slot 0) swaps with p2.
        s.handle(.roomState(Self.room(version: 2, order: ["p2", "p1", "p0", "p3", "p4"])))
        let after = Dictionary(uniqueKeysWithValues: vm.seats.map { ($0.id, $0.slot) })
        #expect(Set(before.keys.filter { before[$0] != after[$0] }) == ["p0", "p2"])
    }

    @Test("Every player can rotate; only the host can swap and mirror")
    func whoCanDoWhat() async {
        let host = SeatingViewModel(session: await session(me: "p0"))
        #expect(host.canRotate)
        #expect(host.canRearrange)

        let guest = SeatingViewModel(session: await session(me: "p1"))
        #expect(guest.canRotate)
        #expect(!guest.canRearrange)
        await guest.swapSeats(slot: 0, with: 1)
        await guest.mirror()
        #expect(sent.isEmpty)
    }

    @Test("Swap and Mirror are disabled while detecting and while paused; rotation never is")
    func disabledStates() async {
        let detecting = SeatingViewModel(session: await session(Self.room(detection: .init(status: .detecting, attemptId: 1, windowMs: 2000))))
        #expect(!detecting.canRearrange)
        #expect(detecting.canRotate)

        let paused = SeatingViewModel(session: await session(Self.room(players: Self.players(5, disconnected: [3]))))
        #expect(!paused.canRearrange)
        #expect(paused.canRotate)

        await detecting.swapSeats(slot: 0, with: 1)
        await detecting.mirror()
        await paused.mirror()
        #expect(sent.isEmpty)

        let pending = SeatingViewModel(session: await session(Self.room(detection: .init(status: .pending, attemptId: 0, windowMs: 2000))))
        #expect(pending.canRearrange) // before any detection the host can already arrange seats
    }

    @Test("Drag-to-swap sends swap_seats for the two slots' players; the same slot sends nothing")
    func swapSends() async {
        let vm = SeatingViewModel(session: await session(Self.room(order: ["p0", "p4", "p2", "p3", "p1"])))
        await vm.swapSeats(slot: 1, with: 3)
        await vm.swapSeats(slot: 2, with: 2)
        await vm.swapSeats(slot: 0, with: 9) // out of range
        #expect(sent == [.swapSeats(.init(playerIdA: "p4", playerIdB: "p3"))])
    }

    @Test("Mirror sends mirror_seating")
    func mirrorSends() async {
        let vm = SeatingViewModel(session: await session())
        await vm.mirror()
        #expect(sent == [.mirrorSeating])
        #expect(vm.mirrorHelpText.contains("tap Mirror to reverse the direction"))
    }
}
