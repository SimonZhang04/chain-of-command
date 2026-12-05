import ChainCore
import SwiftUI
import UIKit

/// Waiting room before the game (#14): the code to share, who has joined,
/// and the host's Start control. Moving on to seating happens in `RootView`
/// when the phase changes; there's no navigation here.
struct LobbyView: View {
    @State private var viewModel: LobbyViewModel
    @State private var isConfirmingLeave = false
    @State private var didCopy = false
    /// Asks for Nearby Interaction while players wait, so iOS's prompt
    /// doesn't land in the middle of seat detection.
    @State private var nearbyPermission = NearbyInteractionPermission.live()
    @Environment(\.scenePhase) private var scenePhase

    init(session: GameSession) {
        _viewModel = State(initialValue: LobbyViewModel(session: session))
    }

    var body: some View {
        VStack(spacing: 0) {
            List {
                if nearbyPermission.status == .denied {
                    Section {
                        NearbyPermissionNotice()
                    }
                }
                Section {
                    codeCard
                }
                Section {
                    ForEach(viewModel.players) { row in
                        playerRow(row)
                    }
                } header: {
                    HStack {
                        Text("Players")
                        Spacer()
                        Text(viewModel.countText).monospacedDigit()
                    }
                }
                .accessibilityIdentifier("lobby.players")
            }
            .animation(.default, value: viewModel.players)

            startControls
                .padding()
        }
        .safeAreaInset(edge: .top) { header }
        .animation(.default, value: nearbyPermission.status)
        .onAppear { nearbyPermission.request() }
        // Gone before detection opens its own sessions in the seating phase.
        .onDisappear { nearbyPermission.release() }
        .onChange(of: scenePhase) { _, phase in
            // Pick up a change made in Settings.
            if phase == .active { nearbyPermission.request() }
        }
        .confirmationDialog(
            "Leave the lobby?",
            isPresented: $isConfirmingLeave,
            titleVisibility: .visible
        ) {
            Button("Leave", role: .destructive) {
                Task { await viewModel.leave() }
            }
        } message: {
            Text(viewModel.leaveConfirmationMessage)
        }
    }

    private var header: some View {
        HStack {
            Text("Lobby").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Leave", role: .destructive) { isConfirmingLeave = true }
                .accessibilityIdentifier("lobby.leave")
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private var codeCard: some View {
        VStack(spacing: 12) {
            Text("Room code").font(.subheadline).foregroundStyle(.secondary)
            Text(viewModel.code)
                .font(.system(size: 56, weight: .bold, design: .monospaced))
                .kerning(8)
                .textSelection(.enabled)
                .accessibilityLabel("Room code \(viewModel.code.map(String.init).joined(separator: " "))")
                .accessibilityIdentifier("lobby.code")
            HStack(spacing: 12) {
                Button {
                    UIPasteboard.general.string = viewModel.code
                    didCopy = true
                } label: {
                    Label(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                ShareLink(item: viewModel.shareMessage) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func playerRow(_ row: LobbyViewModel.PlayerRow) -> some View {
        HStack {
            Text(row.username)
            if row.isYou {
                Text("You").font(.caption.bold()).foregroundStyle(.secondary)
            }
            Spacer()
            if row.isHost {
                Text("Host")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.15), in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var startControls: some View {
        if viewModel.showsStartButton {
            VStack(spacing: 8) {
                Button {
                    Task { await viewModel.startGame() }
                } label: {
                    HStack {
                        if viewModel.isStarting { ProgressView() }
                        Text("Start Game")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!viewModel.canStart)
                .accessibilityIdentifier("lobby.start")
                if let hint = viewModel.startHint {
                    Text(hint).font(.footnote).foregroundStyle(.secondary)
                }
            }
        } else {
            Text(viewModel.waitingText)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
    }
}

/// Shown in the lobby when Nearby Interaction was denied: without it this
/// phone can't measure distances, and seat detection gets less accurate.
private struct NearbyPermissionNotice: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Allow Nearby Interaction so this phone can help detect where everyone is sitting.")
                    .font(.subheadline)
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open Settings") { openURL(url) }
                        .font(.subheadline.bold())
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lobby.nearbyPermissionNotice")
    }
}

#Preview("Host, alone") { LobbyView(session: .preview(.lobby, playerCount: 1)) }
#Preview("Host, enough players") { LobbyView(session: .preview(.lobby, playerCount: 4)) }
#Preview("Non-host") { LobbyView(session: .preview(.lobby, asHost: false, playerCount: 4)) }
#Preview("Full (10)") { LobbyView(session: .preview(.lobby, playerCount: 10)) }
