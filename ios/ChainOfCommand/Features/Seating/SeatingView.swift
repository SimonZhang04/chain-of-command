import ChainCore
import SwiftUI

/// The seating circle (#16): one dot per player at their seat slot, labelled
/// with their name, plus the detection status and the host's Detect seats
/// button (#17). Detection itself runs in `DetectionCoordinator`, which lives
/// beside the session. Rotate, drag-to-swap and Mirror are #18. All layout
/// and gesture maths lives in ChainCore (`SeatLayout`, `SeatingGeometry`,
/// `RotationMath`, `SeatHitTest`).
struct SeatingView: View {
    @State private var viewModel: SeatingViewModel
    /// Optional so previews without one still render.
    @Environment(DetectionCoordinator.self) private var detection: DetectionCoordinator?
    @Environment(GameSession.self) private var session: GameSession?
    @State private var isShowingLogs = false

    init(session: GameSession) {
        _viewModel = State(initialValue: SeatingViewModel(session: session))
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            if let banner = viewModel.banner {
                StatusBanner(banner: banner)
            }
            if let notice = detection?.notice {
                DetectionNoticeView(notice: notice) { detection?.dismissNotice() }
            }
            GeometryReader { proxy in
                SeatCircle(viewModel: viewModel, size: proxy.size)
            }
            .frame(minHeight: 280)
            .overlay(alignment: .topTrailing) {
                Button("Reset view", systemImage: "arrow.counterclockwise") { withAnimation { viewModel.resetRotation() } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .clipShape(Circle())
                    .accessibilityIdentifier("seating.resetView")
            }
            footer
        }
        .padding()
        .onAppear { viewModel.placeInitialRotationIfNeeded() }
        .task { await detection?.seatingScreenAppeared() }
        .sheet(isPresented: $isShowingLogs) { DebugLogView(room: { session?.room }) }
    }

    private var header: some View {
        HStack {
            Text("Seating").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Spacer()
            Text(viewModel.code)
                .font(.headline.monospaced())
                .accessibilityLabel("Room code \(viewModel.code.map(String.init).joined(separator: " "))")
            Text("·").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(viewModel.playerCountText).foregroundStyle(.secondary)
            if DebugTools.shared.isEnabled { // Debug and TestFlight builds
                Button("Debug logs", systemImage: "ladybug") { isShowingLogs = true }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("seating.debugLogs")
                    .padding(.leading, 4)
            }
            LeaveRoomButton().padding(.leading, 8)
        }
    }

    @ViewBuilder private var footer: some View {
        if viewModel.showsHostControls {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        Task { await viewModel.detectSeats() }
                    } label: {
                        Label(viewModel.detectButtonTitle, systemImage: "dot.radiowaves.left.and.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!viewModel.canDetectSeats)
                    .accessibilityIdentifier("seating.detectSeats")
                    Button {
                        Task { await viewModel.mirror() }
                    } label: {
                        Label("Mirror", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(!viewModel.canRearrange)
                    .accessibilityIdentifier("seating.mirror")
                    MirrorHelpButton(text: viewModel.mirrorHelpText)
                }
                Text(viewModel.readyCountText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("seating.readyCount")
            }
            .accessibilityIdentifier("seating.hostControls")
        } else {
            Text(viewModel.nonHostCaption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("seating.nonHostCaption")
        }
    }
}

/// The ⓘ next to Mirror.
private struct MirrorHelpButton: View {
    let text: String
    @State private var isShowing = false

    var body: some View {
        Button("About Mirror", systemImage: "info.circle") { isShowing = true }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("seating.mirrorHelp")
            .popover(isPresented: $isShowing) {
                Text(text)
                    .font(.subheadline)
                    .padding()
                    .frame(idealWidth: 260)
                    .fixedSize(horizontal: false, vertical: true)
                    .presentationCompactAdaptation(.popover)
            }
    }
}

/// The table and the players' dots and labels, plus the seating gestures
/// (#18): every player can spin their own view (one-finger drag along the
/// ring, or two-finger twist); the host can long-press a dot and drop it on
/// another seat to swap them. The maths is in `RotationMath`/`SeatHitTest`.
private struct SeatCircle: View {
    let viewModel: SeatingViewModel
    let size: CGSize

    static let space = "seatCircle"

    /// A one-finger rotate drag in progress. `blocked`: it started on a dot
    /// the host could drag instead, so it doesn't rotate.
    private struct RotateTrack: Equatable {
        var last: CGPoint
        var blocked: Bool
    }

    /// The host's dot drag in progress (after the long press).
    private struct SeatDrag: Equatable {
        let slot: Int
        var location: CGPoint
        var target: Int?
    }

    // Gesture state resets on its own if a gesture is cancelled (for
    // example when detection starts mid-drag and swapping turns off).
    @GestureState private var rotateTrack: RotateTrack?
    @GestureState private var twistLast: Double = 0
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.35, dampingFraction: 0.8)))
    private var seatDrag: SeatDrag?

    var body: some View {
        let count = viewModel.seatCount
        let geometry = SeatingGeometry(size: size, count: count)
        let rotation = viewModel.localRotation
        let hitTest = SeatHitTest(geometry: geometry, count: count, rotationDegrees: rotation)
        ZStack {
            Circle()
                .fill(.quaternary)
                .frame(width: geometry.seatRadius * 2, height: geometry.seatRadius * 2)
                .position(geometry.center)
                .accessibilityHidden(true)
            ForEach(viewModel.seats) { seat in
                let home = geometry.seatPoint(slot: seat.slot, count: count, rotationDegrees: rotation)
                let dragging = seatDrag?.slot == seat.slot
                SeatMarker(seat: seat, geometry: geometry,
                           isDragging: dragging, isDropTarget: seatDrag?.target == seat.slot)
                    .padding(8) // a bigger grab area than the dot
                    .contentShape(Circle())
                    .gesture(swapGesture(slot: seat.slot, home: home, hitTest: hitTest),
                             including: viewModel.canRearrange ? .all : .subviews)
                    .position(dragging ? seatDrag?.location ?? home : home)
                    .zIndex(dragging ? 1 : 0)
                SeatLabel(seat: seat)
                    .frame(width: geometry.labelSize.width, height: geometry.labelSize.height)
                    .position(center(of: geometry.labelFrame(slot: seat.slot, count: count, rotationDegrees: rotation)))
                    .opacity(dragging ? 0.3 : 1)
                    .accessibilityHidden(true) // the marker carries the full label
            }
        }
        .contentShape(Rectangle()) // drags on empty table space rotate too
        .coordinateSpace(.named(Self.space))
        .gesture(rotateGesture(center: geometry.center, hitTest: hitTest))
        .simultaneousGesture(twistGesture)
        // Light tap when the dragged dot is over a seat it can swap with.
        .sensoryFeedback(.impact(weight: .light), trigger: seatDrag?.target) { _, new in new != nil }
        // Order changes (re-detect, swaps) glide to the new seats; the local
        // rotation stays as it is.
        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: viewModel.seats.map(\.slot))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Seating circle, clockwise")
    }

    /// One finger along the ring (not starting on a draggable dot) spins
    /// this phone's view. Local only.
    private func rotateGesture(center: CGPoint, hitTest: SeatHitTest) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .updating($rotateTrack) { value, track, _ in
                if track == nil {
                    let onDot = viewModel.canRearrange && hitTest.slot(at: value.startLocation) != nil
                    track = RotateTrack(last: value.startLocation, blocked: onDot)
                }
                guard var current = track, !current.blocked else { return }
                viewModel.rotate(by: RotationMath.delta(from: current.last, to: value.location, center: center))
                current.last = value.location
                track = current
            }
    }

    /// Two-finger twist also spins the view.
    private var twistGesture: some Gesture {
        RotateGesture()
            .updating($twistLast) { value, last, _ in
                let degrees = value.rotation.degrees
                viewModel.rotate(by: degrees - last)
                last = degrees
            }
    }

    /// Host only: long-press a dot, drag it onto another seat, let go to
    /// swap. Off-ring or back on its own seat: it snaps back, nothing sent.
    private func swapGesture(slot: Int, home: CGPoint, hitTest: SeatHitTest) -> some Gesture {
        LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)))
            .updating($seatDrag) { value, drag, _ in
                guard case .second(true, let dragValue) = value else { return }
                let location = dragValue?.location ?? home
                drag = SeatDrag(slot: slot, location: location,
                                target: hitTest.dropTarget(for: location, draggedSlot: slot))
            }
            .onEnded { value in
                guard case .second(true, let dragValue?) = value,
                      let target = hitTest.dropTarget(for: dragValue.location, draggedSlot: slot) else { return }
                Task { await viewModel.swapSeats(slot: slot, with: target) }
            }
    }

    private func center(of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }
}

private struct SeatMarker: View {
    let seat: SeatingViewModel.Seat
    let geometry: SeatingGeometry
    var isDragging = false
    var isDropTarget = false

    var body: some View {
        ZStack {
            Circle()
                .fill(seat.isYou ? Color.accentColor : Color.secondary)
                .frame(width: geometry.dotDiameter, height: geometry.dotDiameter)
            if isDropTarget {
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .frame(width: geometry.dotDiameter + 12, height: geometry.dotDiameter + 12)
            }
            if seat.isHost {
                Image(systemName: "crown.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.yellow)
                    .offset(y: -geometry.dotDiameter / 2 - 6)
            }
            if !seat.isConnected {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .scaleEffect(isDragging ? 1.25 : 1)
        .shadow(radius: isDragging ? 4 : 0)
        .opacity(seat.isConnected ? 1 : 0.4)
        .accessibilityElement()
        .accessibilityLabel(seat.accessibilityLabel)
        .accessibilityIdentifier("seat.\(seat.slot)")
    }
}

private struct SeatLabel: View {
    let seat: SeatingViewModel.Seat

    var body: some View {
        VStack(spacing: 0) {
            Text(seat.username)
                .font(.caption.weight(seat.isYou ? .bold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
            if seat.isYou {
                Text("You").font(.caption2.bold()).foregroundStyle(Color.accentColor)
            } else if !seat.isConnected {
                Text("disconnected").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .opacity(seat.isConnected ? 1 : 0.5)
    }
}

/// "Allow Nearby Interaction…" / "This iPhone can't measure distance…".
/// Non-blocking: the game carries on, and the player can dismiss it.
private struct DetectionNoticeView: View {
    let notice: DetectionCoordinator.Notice
    let dismiss: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(notice.message).font(.subheadline)
                if notice.offersSettingsLink, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open Settings") { openURL(url) }
                        .font(.subheadline.bold())
                }
            }
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.footnote.bold())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss")
        }
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("seating.detectionNotice")
    }
}

private struct StatusBanner: View {
    let banner: SeatingViewModel.Banner

    var body: some View {
        HStack(spacing: 8) {
            switch banner.style {
            case .progress: ProgressView()
            case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .failure: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            case .info: Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            Text(banner.text).font(.subheadline)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("seating.status")
    }
}

// MARK: Previews

/// The seating view with its session also in the environment (Leave needs it).
@MainActor
private func seatingPreview(_ session: GameSession) -> some View {
    SeatingView(session: session).environment(session)
}

private let detecting = DetectionState(status: .detecting, attemptId: 1, windowMs: 2000)
private let complete = DetectionState(status: .complete, attemptId: 1, windowMs: 2000, missingPairs: 0)
private let partial = DetectionState(status: .complete, attemptId: 1, windowMs: 2000, missingPairs: 2)
private let failed = DetectionState(status: .failed, attemptId: 1, windowMs: 2000, failureReason: .insufficientData)

#Preview("2 players, host, pending") { seatingPreview(.preview(.seating, playerCount: 2)) }
#Preview("5 players, guest, pending") { seatingPreview(.preview(.seating, asHost: false, playerCount: 5)) }
#Preview("10 players, host") { seatingPreview(.preview(.seating, playerCount: 10)) }
#Preview("Detecting") { seatingPreview(.preview(.seating, playerCount: 5, detection: detecting)) }
#Preview("Complete") { seatingPreview(.preview(.seating, asHost: false, playerCount: 5, detection: complete)) }
#Preview("Missing pairs") { seatingPreview(.preview(.seating, playerCount: 6, detection: partial)) }
#Preview("Failed") { seatingPreview(.preview(.seating, asHost: false, playerCount: 6, detection: failed)) }
#Preview("10 long names, SE") {
    seatingPreview(.preview(.seating, playerCount: 10, longNames: true))
        .frame(width: 375, height: 667)
}
