import ChainCore
import SwiftUI

/// The seating circle (#16): one dot per player at their seat slot, labelled
/// with their name, plus the detection status and the host's Detect seats
/// button (#17). Detection itself runs in `DetectionCoordinator`, which lives
/// beside the session. Host gestures are #18. All layout maths lives in
/// `SeatLayout`/`SeatingGeometry` (ChainCore).
struct SeatingView: View {
    @State private var viewModel: SeatingViewModel
    /// Optional so previews without one still render.
    @Environment(DetectionCoordinator.self) private var detection: DetectionCoordinator?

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
            footer
        }
        .padding()
        .onAppear { viewModel.placeInitialRotationIfNeeded() }
        .task { await detection?.seatingScreenAppeared() }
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
            LeaveRoomButton().padding(.leading, 8)
        }
    }

    @ViewBuilder private var footer: some View {
        if viewModel.showsHostControls {
            HStack(spacing: 12) {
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

/// The table and the players' dots and labels.
private struct SeatCircle: View {
    let viewModel: SeatingViewModel
    let size: CGSize

    var body: some View {
        let count = viewModel.seatCount
        let geometry = SeatingGeometry(size: size, count: count)
        let rotation = viewModel.localRotation
        ZStack {
            Circle()
                .fill(.quaternary)
                .frame(width: geometry.seatRadius * 2, height: geometry.seatRadius * 2)
                .position(geometry.center)
                .accessibilityHidden(true)
            ForEach(viewModel.seats) { seat in
                SeatMarker(seat: seat, geometry: geometry)
                    .position(geometry.seatPoint(slot: seat.slot, count: count, rotationDegrees: rotation))
                SeatLabel(seat: seat)
                    .frame(width: geometry.labelSize.width, height: geometry.labelSize.height)
                    .position(center(of: geometry.labelFrame(slot: seat.slot, count: count, rotationDegrees: rotation)))
                    .accessibilityHidden(true) // the marker carries the full label
            }
        }
        // Order changes (re-detect, swaps) glide to the new seats; the local
        // rotation stays as it is.
        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: viewModel.seats.map(\.slot))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Seating circle, clockwise")
    }

    private func center(of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }
}

private struct SeatMarker: View {
    let seat: SeatingViewModel.Seat
    let geometry: SeatingGeometry

    var body: some View {
        ZStack {
            Circle()
                .fill(seat.isYou ? Color.accentColor : Color.secondary)
                .frame(width: geometry.dotDiameter, height: geometry.dotDiameter)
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
