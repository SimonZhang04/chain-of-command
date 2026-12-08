import Foundation
import Observation

/// What the seating screen shows (#16), derived from the session's snapshot.
/// Detection itself runs in `DetectionCoordinator` (#17). Rotation is local to
/// this phone; swap and mirror are the host's (#18).
@MainActor
@Observable
public final class SeatingViewModel {
    /// One player's dot on the circle.
    public struct Seat: Identifiable, Equatable, Sendable {
        public let id: String
        public let username: String
        /// Index in `seating.order`: a stable seat slot (not tied to the host).
        public let slot: Int
        public let isYou: Bool
        public let isHost: Bool
        public let isConnected: Bool
        /// "Alice, seat 3 of 6" (1-based, clockwise), plus "you"/"host"/"disconnected".
        public let accessibilityLabel: String
    }

    /// The detection status banner.
    public struct Banner: Equatable, Sendable {
        public enum Style: Equatable, Sendable { case info, progress, success, warning, failure }
        public let style: Style
        public let text: String
    }

    /// Where slot 0 is drawn, in degrees clockwise from 12 o'clock. Local to
    /// this phone: set once (own seat at the bottom) and never changed by
    /// snapshots. Changed only by the rotate gesture (#18).
    public var localRotation: Double = 0
    public private(set) var hasPlacedRotation = false

    @ObservationIgnored private let session: GameSession

    public init(session: GameSession) {
        self.session = session
    }

    private var room: RoomState? { session.room }
    private var seating: SeatingState? { room?.seating }

    // MARK: Header

    public var code: String { room?.code ?? "" }
    public var playerCountText: String {
        let n = seating?.order.count ?? 0
        return n == 1 ? "1 player" : "\(n) players"
    }

    // MARK: Seats

    public var seatCount: Int { seating?.order.count ?? 0 }

    /// Seats in clockwise slot order (the order VoiceOver reads them).
    public var seats: [Seat] {
        guard let room, let order = seating?.order else { return [] }
        let byID = Dictionary(room.players.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return order.enumerated().map { slot, id in
            let player = byID[id]
            let name = player?.username ?? "Unknown"
            let isYou = id == session.localPlayerId
            let isHost = id == room.hostPlayerId
            let connected = player?.connected ?? false
            var label = "\(name), seat \(slot + 1) of \(order.count)"
            if isYou { label += ", you" }
            if isHost { label += ", host" }
            if !connected { label += ", disconnected" }
            return Seat(id: id, username: name, slot: slot, isYou: isYou, isHost: isHost,
                        isConnected: connected, accessibilityLabel: label)
        }
    }

    /// Sets the initial rotation once, when the screen first appears and the
    /// local player has a seat. Later snapshots never change it.
    public func placeInitialRotationIfNeeded() {
        guard !hasPlacedRotation, let order = seating?.order, let me = session.localPlayerId,
              let slot = order.firstIndex(of: me) else { return }
        localRotation = SeatLayout.defaultRotation(localSlot: slot, count: order.count)
        hasPlacedRotation = true
    }

    // MARK: Status

    public var isHost: Bool { session.isHost }
    /// Only the host gets the seating control area (#17/#18 fill it).
    public var showsHostControls: Bool { session.isHost }
    public let nonHostCaption = "The host is arranging seats"

    /// "N/M phones ready to measure": connected players whose phone has
    /// opened the seating screen and sent `seating_ready`, over connected
    /// players. It's sent before any detection, so it isn't a count of
    /// distances measured.
    public var readyCountText: String {
        guard let room, let seating else { return "" }
        let connected = room.players.filter(\.connected)
        let ready = Set(seating.readyPlayerIds)
        let readyConnected = connected.filter { ready.contains($0.id) }.count
        return "\(readyConnected)/\(connected.count) phones ready to measure"
    }

    // MARK: Detect seats (#17)

    /// "Detect seats" before the first attempt, "Re-detect" after.
    public var detectButtonTitle: String {
        (seating?.detection.attemptId ?? 0) == 0 ? "Detect seats" : "Re-detect"
    }

    /// The host's Detect seats button. Enabled even if not everyone is ready
    /// (one stuck phone mustn't block the game); disabled while an attempt is
    /// running, while the request is in flight, or while the game is paused.
    public var canDetectSeats: Bool {
        guard session.isHost, let room, let seating, !room.isPaused else { return false }
        return seating.detection.status != .detecting && session.pendingRequest != .startDetection
    }

    public func detectSeats() async {
        guard canDetectSeats else { return }
        await session.startDetection()
    }

    // MARK: Rotate, swap, mirror (#18)

    /// Every player can spin their own view, always (even while detecting).
    /// It's local: nothing is sent to the server.
    public let canRotate = true

    /// Turns this phone's view by `degrees` (positive = clockwise).
    public func rotate(by degrees: Double) {
        localRotation = SeatLayout.normalized(localRotation + degrees)
    }

    /// Back to the default view: this player's own seat at the bottom.
    public func resetRotation() {
        guard let order = seating?.order, let me = session.localPlayerId,
              let slot = order.firstIndex(of: me) else { return }
        localRotation = SeatLayout.defaultRotation(localSlot: slot, count: order.count)
    }

    /// Whether the host can swap seats and mirror right now. The server
    /// rejects both while paused (`invalid_phase`) and during an attempt
    /// (`detection_in_progress`), so the controls grey out instead.
    public var canRearrange: Bool {
        guard session.isHost, let room, let seating, !room.isPaused else { return false }
        return seating.detection.status != .detecting
    }

    public let mirrorHelpText = "If the circle is flipped compared to the table, tap Mirror to reverse the direction."

    /// Swaps the players in two seat slots (drag-to-swap). Nothing is sent
    /// for the same slot or an out-of-range one.
    public func swapSeats(slot a: Int, with b: Int) async {
        guard canRearrange, a != b, let order = seating?.order,
              order.indices.contains(a), order.indices.contains(b) else { return }
        await session.swapSeats(order[a], order[b])
    }

    public func mirror() async {
        guard canRearrange else { return }
        await session.mirrorSeating()
    }

    public var banner: Banner? {
        guard let detection = seating?.detection else { return nil }
        switch detection.status {
        case .pending:
            return Banner(style: .info, text: isHost ? readyCountText : "Waiting for the host to detect seats")
        case .detecting:
            return Banner(style: .progress, text: "Detecting positions… keep phones on the table")
        case .complete:
            if let missing = detection.missingPairs, missing > 0 {
                return Banner(style: .warning,
                              text: "Some distances couldn't be measured. Check the circle and adjust if needed.")
            }
            return Banner(style: .success, text: "Positions detected")
        case .failed:
            return Banner(style: .failure, text: "Couldn't detect positions. " + failureText(detection))
        case .unknown:
            return Banner(style: .info, text: "Seat detection status unavailable")
        }
    }

    /// Why an attempt failed. For "not enough data" it names the phones
    /// behind it, from the attempt's reports (PROTOCOL.md §4.4.1): a phone
    /// that reported `supported: false` couldn't range, which on the UWB
    /// iPhones this game needs almost always means Nearby Interaction is off
    /// for the app; a phone with no report didn't answer in time (left the
    /// screen, locked, or disconnected). The reports only shape this message,
    /// never game logic.
    func failureText(_ detection: DetectionState) -> String {
        guard detection.failureReason == .insufficientData, let reports = detection.reports,
              let order = seating?.order else { return Self.failureText(detection.failureReason) }
        let byID = Dictionary(reports.map { ($0.playerId, $0) }, uniquingKeysWith: { a, _ in a })
        let couldNotMeasure = order.filter { byID[$0]?.supported == false }
        let noResponse = order.filter { byID[$0] == nil }
        guard !couldNotMeasure.isEmpty || !noResponse.isEmpty else { return Self.failureText(detection.failureReason) }

        var parts: [String] = []
        if !couldNotMeasure.isEmpty {
            parts.append("Couldn't measure: \(names(couldNotMeasure)). "
                         + "Check that Nearby Interaction is on in Settings → Chain of Command.")
        }
        if !noResponse.isEmpty {
            parts.append("No response from: \(names(noResponse)). Keep the app open on this screen.")
        }
        parts.append("Then try again.")
        return parts.joined(separator: " ")
    }

    /// "Bob", "Bob and you", "Bob, Carol and Dave", in seat order.
    private func names(_ ids: [String]) -> String {
        let byID = Dictionary((room?.players ?? []).map { ($0.id, $0.username) }, uniquingKeysWith: { a, _ in a })
        let names = ids.map { $0 == session.localPlayerId ? "you" : (byID[$0] ?? "Unknown") }
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    static func failureText(_ reason: DetectionFailureReason?) -> String {
        switch reason {
        case .insufficientData?:
            "Not enough phones could measure distances. Make sure everyone is on this screen with their phone on the table, then try again."
        case .solverError?:
            "Something went wrong working out the seats. Try again."
        case .unknown?, nil:
            "Try again."
        }
    }
}
