import Foundation
import Testing
@testable import ChainCore

@MainActor
@Suite("SeatingViewModel")
struct SeatingViewModelTests {
    private static func players(_ n: Int, disconnected: Set<Int> = []) -> [PlayerInfo] {
        (0..<n).map { PlayerInfo(id: "p\($0)", username: "Player \($0)", isHost: $0 == 0, connected: !disconnected.contains($0)) }
    }

    private func session(
        players: [PlayerInfo], order: [String]? = nil, ready: [String] = [],
        detection: DetectionState = .init(status: .pending, attemptId: 0, windowMs: 2000),
        me: String, version: Int = 1
    ) -> GameSession {
        let session = GameSession.preview(.title)
        let room = RoomState(code: "KXQT", version: version, phase: .seating, hostPlayerId: "p0",
                             minPlayers: 2, maxPlayers: 10, players: players,
                             seating: SeatingState(order: order ?? players.map(\.id), readyPlayerIds: ready, detection: detection))
        session.handle(.roomJoined(.init(playerId: me, sessionToken: "t", room: room)))
        return session
    }

    @Test("Banner text for each detection status", arguments: [
        (DetectionState(status: .pending, attemptId: 0, windowMs: 2000), false, "Waiting for the host to detect seats"),
        (DetectionState(status: .pending, attemptId: 0, windowMs: 2000), true, "1/3 phones ready to measure"),
        (DetectionState(status: .detecting, attemptId: 1, windowMs: 2000), false, "Detecting positions… keep phones on the table"),
        (DetectionState(status: .complete, attemptId: 1, windowMs: 2000, missingPairs: 0), false, "Positions detected"),
        (DetectionState(status: .complete, attemptId: 1, windowMs: 2000, missingPairs: 2), false,
         "Some distances couldn't be measured. Check the circle and adjust if needed."),
    ])
    func banner(detection: DetectionState, asHost: Bool, text: String) {
        let vm = SeatingViewModel(session: session(players: Self.players(3), ready: ["p1"], detection: detection,
                                                   me: asHost ? "p0" : "p1"))
        #expect(vm.banner?.text == text)
    }

    @Test("Failed banner maps the reason to friendly text")
    func failedBanner() {
        let insufficient = SeatingViewModel(session: session(
            players: Self.players(3),
            detection: .init(status: .failed, attemptId: 2, windowMs: 2000, failureReason: .insufficientData), me: "p1"))
        #expect(insufficient.banner?.style == .failure)
        #expect(insufficient.banner?.text.hasPrefix("Couldn't detect positions. Not enough phones") == true)
        let solver = SeatingViewModel(session: session(
            players: Self.players(3),
            detection: .init(status: .failed, attemptId: 2, windowMs: 2000, failureReason: .solverError), me: "p1"))
        #expect(solver.banner?.text.contains("Something went wrong") == true)
    }

    @Test("Not enough data: names phones that couldn't measure and phones that didn't respond")
    func failedBannerNamesPhones() {
        let reports = [
            DetectionReport(playerId: "p0", supported: true, measurements: []),
            DetectionReport(playerId: "p1", supported: false, measurements: []),
            DetectionReport(playerId: "p3", supported: false, measurements: []),
        ]
        let vm = SeatingViewModel(session: session(
            players: Self.players(5),
            detection: .init(status: .failed, attemptId: 2, windowMs: 2000,
                             failureReason: .insufficientData, reports: reports),
            me: "p3"))
        #expect(vm.banner?.text == "Couldn't detect positions. "
                + "Couldn't measure: Player 1 and you. Check that Nearby Interaction is on in Settings → Chain of Command. "
                + "No response from: Player 2 and Player 4. Keep the app open on this screen. Then try again.")
    }

    @Test("Not enough data with only one kind of problem mentions just that one")
    func failedBannerOneProblem() {
        let reports = ["p0", "p1"].map { DetectionReport(playerId: $0, supported: true, measurements: []) }
        let vm = SeatingViewModel(session: session(
            players: Self.players(3),
            detection: .init(status: .failed, attemptId: 2, windowMs: 2000,
                             failureReason: .insufficientData, reports: reports),
            me: "p0"))
        #expect(vm.banner?.text == "Couldn't detect positions. "
                + "No response from: Player 2. Keep the app open on this screen. Then try again.")
    }

    @Test("Not enough data with every phone reporting keeps the general advice")
    func failedBannerEveryoneReported() {
        let reports = ["p0", "p1"].map { DetectionReport(playerId: $0, supported: true, measurements: []) }
        let vm = SeatingViewModel(session: session(
            players: Self.players(2),
            detection: .init(status: .failed, attemptId: 2, windowMs: 2000,
                             failureReason: .insufficientData, reports: reports),
            me: "p0"))
        #expect(vm.banner?.text.hasPrefix("Couldn't detect positions. Not enough phones") == true)
    }

    @Test("Ready count counts only connected players")
    func readyCount() {
        let vm = SeatingViewModel(session: session(players: Self.players(4, disconnected: [3]), ready: ["p0", "p3"], me: "p0"))
        #expect(vm.readyCountText == "1/3 phones ready to measure")
    }

    @Test("Seats follow order (slots), flagging you, the host and disconnected players")
    func seats() {
        let vm = SeatingViewModel(session: session(
            players: Self.players(4, disconnected: [2]), order: ["p2", "p0", "p3", "p1"], me: "p3"))
        let seats = vm.seats
        #expect(seats.map(\.id) == ["p2", "p0", "p3", "p1"])
        #expect(seats.map(\.slot) == [0, 1, 2, 3])
        #expect(seats.filter(\.isYou).map(\.id) == ["p3"])
        #expect(seats.filter(\.isHost).map(\.id) == ["p0"], "the host isn't pinned to slot 0")
        #expect(seats.filter { !$0.isConnected }.map(\.id) == ["p2"])
        #expect(seats[1].accessibilityLabel == "Player 0, seat 2 of 4, host")
        #expect(seats[2].accessibilityLabel == "Player 3, seat 3 of 4, you")
        #expect(seats[0].accessibilityLabel == "Player 2, seat 1 of 4, disconnected")
    }

    @Test("Only the host gets the control area; others see the caption")
    func hostControls() {
        #expect(SeatingViewModel(session: session(players: Self.players(3), me: "p0")).showsHostControls)
        let guest = SeatingViewModel(session: session(players: Self.players(3), me: "p2"))
        #expect(!guest.showsHostControls)
        #expect(guest.nonHostCaption == "The host is arranging seats")
    }

    @Test("Initial rotation puts your seat at the bottom, once; later order changes keep it")
    func rotationIsLocalAndSticky() {
        let s = session(players: Self.players(5), me: "p2")
        let vm = SeatingViewModel(session: s)
        vm.placeInitialRotationIfNeeded()
        let initial = vm.localRotation
        #expect(initial == SeatLayout.defaultRotation(localSlot: 2, count: 5))
        #expect(vm.hasPlacedRotation)

        // A swap moves the local player to another slot: rotation is untouched.
        var room = s.room!
        room.version = 2
        room.seating!.order = ["p0", "p1", "p4", "p3", "p2"]
        s.handle(.roomState(room))
        vm.placeInitialRotationIfNeeded()
        #expect(vm.localRotation == initial)
        #expect(vm.seats.first { $0.isYou }?.slot == 4)
    }

    // MARK: Detect seats (#17)

    @Test("Detect seats: host only, titled by attempt, enabled when not everyone is ready")
    func detectButton() {
        let host = SeatingViewModel(session: session(players: Self.players(4), ready: ["p0"], me: "p0"))
        #expect(host.detectButtonTitle == "Detect seats")
        #expect(host.canDetectSeats) // only 1/4 ready, still allowed
        #expect(host.readyCountText == "1/4 phones ready to measure")

        let guest = SeatingViewModel(session: session(players: Self.players(4), me: "p1"))
        #expect(!guest.canDetectSeats)

        let after = SeatingViewModel(session: session(
            players: Self.players(4), detection: .init(status: .complete, attemptId: 1, windowMs: 2000, missingPairs: 0), me: "p0"))
        #expect(after.detectButtonTitle == "Re-detect")
        #expect(after.canDetectSeats)
    }

    @Test("Detect seats is disabled while detecting and while the request is in flight")
    func detectButtonDisabled() async {
        let detecting = SeatingViewModel(session: session(
            players: Self.players(3), detection: .init(status: .detecting, attemptId: 1, windowMs: 2000), me: "p0"))
        #expect(!detecting.canDetectSeats)

        let s = session(players: Self.players(3), me: "p0")
        let vm = SeatingViewModel(session: s)
        await vm.detectSeats()
        #expect(s.pendingRequest == .startDetection)
        #expect(!vm.canDetectSeats)

        // The server starts attempt 1: the request is done; the button stays
        // off until the attempt ends.
        var room = s.room!
        room.version = 2
        room.seating!.detection = .init(status: .detecting, attemptId: 1, windowMs: 2000)
        s.handle(.roomState(room))
        #expect(s.pendingRequest == nil)
        #expect(!vm.canDetectSeats)
        room.version = 3
        room.seating!.detection = .init(status: .complete, attemptId: 1, windowMs: 2000, missingPairs: 0)
        s.handle(.roomState(room))
        #expect(vm.canDetectSeats)
    }

    @Test("Detect seats is disabled while the game is paused")
    func detectButtonPaused() {
        let vm = SeatingViewModel(session: session(players: Self.players(3, disconnected: [2]), me: "p0"))
        #expect(!vm.canDetectSeats)
    }

    @Test("Header shows the code and player count")
    func header() {
        let vm = SeatingViewModel(session: session(players: Self.players(6), me: "p1"))
        #expect(vm.code == "KXQT")
        #expect(vm.playerCountText == "6 players")
        #expect(vm.seatCount == 6)
    }
}
