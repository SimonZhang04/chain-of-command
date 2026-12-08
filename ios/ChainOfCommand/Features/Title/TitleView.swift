import ChainCore
import SwiftUI

/// The first screen: enter a name, then host a game or join one by code (#13),
/// or rejoin a recent room. All logic lives in `TitleViewModel`.
struct TitleView: View {
    @State private var viewModel: TitleViewModel
    @Environment(GameSession.self) private var session
    @FocusState private var isUsernameFocused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var isShowingDebugSettings = false
    #if DEBUG
    /// Re-reads the dev server switch after Debug Settings closes.
    @State private var devSwitchRefresh = 0
    #endif

    init(session: GameSession) {
        _viewModel = State(initialValue: TitleViewModel(session: session, checkOpenRooms: { rooms in
            try await OpenRoomsCheck.openCodes(of: rooms, serverURL: AppBuild.serverURL)
        }))
    }

    var body: some View {
        @Bindable var viewModel = viewModel
        ScrollView {
            VStack(spacing: 32) {
                title
                usernameField
                buttons
                if !viewModel.isJoinSheetPresented {
                    ServerWakingNotice(viewModel: viewModel)
                }
                if !viewModel.recentRooms.isEmpty {
                    recentRooms
                }
                #if DEBUG
                DevServerSwitch(isDisabled: viewModel.isBusy)
                    .id(devSwitchRefresh)
                #endif
            }
            .padding(24)
            .frame(maxWidth: 500)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        // Start a sleeping server now, so Host/Join doesn't wait for it, and
        // find out which recent rooms are still open.
        .task { await refreshFromServer() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshFromServer() } }
        }
        // Joining succeeded (or the session changed screen): close the sheet
        // so its inline error handling doesn't outlive this screen.
        .onDisappear { viewModel.isJoinSheetPresented = false }
        // An invite link opened the app (or arrived while on this screen).
        .onChange(of: session.pendingInviteCode, initial: true) { _, code in
            guard code != nil else { return }
            isUsernameFocused = false
            Task { await viewModel.consumeInvite() }
        }
        .sheet(isPresented: $viewModel.isJoinSheetPresented) {
            JoinRoomSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $isShowingDebugSettings, onDismiss: refreshDevSwitch) { DebugSettingsView() }
    }

    private func refreshDevSwitch() {
        #if DEBUG
        devSwitchRefresh += 1
        #endif
    }

    private var title: some View {
        Text("Chain of Command")
            .font(.largeTitle.bold())
            .multilineTextAlignment(.center)
            .padding(.top, 48)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("root.title")
            // Debug and TestFlight builds only (see `DebugTools`).
            .onLongPressGesture { if DebugTools.shared.isEnabled { isShowingDebugSettings = true } }
            .accessibilityHint(DebugTools.shared.isEnabled ? "Long-press to open debug settings" : "")
    }

    private var usernameField: some View {
        @Bindable var viewModel = viewModel
        return VStack(alignment: .leading, spacing: 6) {
            Text("Your name").font(.headline)
            TextField("Name", text: $viewModel.username)
                .textFieldStyle(.roundedBorder)
                .textContentType(.nickname)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($isUsernameFocused)
                .accessibilityLabel("Your name")
                .accessibilityIdentifier("title.username")
            if let message = viewModel.usernameMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("title.usernameMessage")
            }
        }
    }

    private func refreshFromServer() async {
        async let wake: Void = ServerWakeUp.ping(serverURL: AppBuild.serverURL)
        await viewModel.refreshOpenRooms()
        await wake
    }

    /// Rooms this phone was in recently that are still open. Rejoin gets the
    /// old seat back if the room still has it (a paused game included), or
    /// joins its lobby under the name used there.
    private var recentRooms: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Open rooms").font(.headline)
            ForEach(viewModel.recentRooms) { room in
                RecentRoomRow(
                    room: room,
                    isRejoining: viewModel.isRejoining(room),
                    canRejoin: viewModel.canRejoin,
                    rejoin: {
                        isUsernameFocused = false
                        Task { await viewModel.rejoin(room) }
                    },
                    forget: { withAnimation { viewModel.forget(room) } }
                )
            }
        }
        .accessibilityIdentifier("title.recentRooms")
    }

    private var buttons: some View {
        VStack(spacing: 12) {
            Button {
                isUsernameFocused = false
                Task { await viewModel.host() }
            } label: {
                HStack {
                    if viewModel.isHosting { ProgressView() }
                    Text("Host Game")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!viewModel.canStart)
            .accessibilityIdentifier("title.host")

            Button {
                isUsernameFocused = false
                viewModel.openJoinSheet()
            } label: {
                Text("Join Game").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(!viewModel.canStart)
            .accessibilityIdentifier("title.join")
        }
    }
}

/// "Waking up the server…" with Cancel, shown when host, join or rejoin has
/// waited a few seconds for the server to answer: a sleeping server takes up
/// to a minute to start. Quick connects never show it.
struct ServerWakingNotice: View {
    let viewModel: TitleViewModel
    @State private var isShowing = false

    var body: some View {
        Group {
            if isShowing {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Waking up the server… this can take up to a minute.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button("Cancel", role: .cancel) { viewModel.cancelWaitingForServer() }
                        .font(.footnote)
                        .accessibilityIdentifier("title.cancelWaiting")
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("title.serverWaking")
            }
        }
        .task(id: viewModel.isWaitingForServer) {
            isShowing = false
            guard viewModel.isWaitingForServer else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { withAnimation { isShowing = true } }
        }
    }
}

/// One open recent room. Tapping the row rejoins it under the name used there.
private struct RecentRoomRow: View {
    let room: RecentRoom
    let isRejoining: Bool
    let canRejoin: Bool
    let rejoin: () -> Void
    let forget: () -> Void

    var body: some View {
        Button(action: rejoin) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(room.code)
                        .font(.title3.monospaced().bold())
                        .foregroundStyle(.primary)
                    Text("as \(room.username) · \(room.lastJoined, format: .relative(presentation: .named))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isRejoining {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.right")
                        .font(.footnote.bold())
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canRejoin)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button("Remove from list", systemImage: "trash", role: .destructive, action: forget)
        }
        .accessibilityLabel("Room \(room.code.map(String.init).joined(separator: " ")), as \(room.username)")
        .accessibilityHint("Rejoins this room")
        .accessibilityAction(named: "Remove from list", forget)
        .accessibilityIdentifier("title.rejoin.\(room.code)")
    }
}

@MainActor
private func titlePreview(_ session: GameSession) -> some View {
    TitleView(session: session).environment(session)
}

#Preview { titlePreview(.preview(.title)) }

#Preview("Recent rooms") { titlePreview(.preview(.title, recentRoomCodes: ["KXQT", "MBRZ"])) }

#Preview("Largest text") {
    titlePreview(.preview(.title))
        .dynamicTypeSize(.accessibility5)
}
