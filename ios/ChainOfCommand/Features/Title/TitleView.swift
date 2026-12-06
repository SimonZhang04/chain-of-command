import ChainCore
import SwiftUI

/// The first screen: enter a name, then host a game or join one by code (#13),
/// or rejoin a recent room. All logic lives in `TitleViewModel`.
struct TitleView: View {
    @State private var viewModel: TitleViewModel
    @Environment(GameSession.self) private var session
    @FocusState private var isUsernameFocused: Bool
    #if DEBUG
    @State private var isShowingDebugSettings = false
    /// Re-reads the dev server switch after Debug Settings closes.
    @State private var devSwitchRefresh = 0
    #endif

    init(session: GameSession) {
        _viewModel = State(initialValue: TitleViewModel(session: session))
    }

    var body: some View {
        @Bindable var viewModel = viewModel
        ScrollView {
            VStack(spacing: 32) {
                title
                usernameField
                buttons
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
        // Joining succeeded (or the session changed screen): close the sheet
        // so its inline error handling doesn't outlive this screen.
        .onDisappear { viewModel.isJoinSheetPresented = false }
        // An invite link opened the app (or arrived while on this screen).
        .onChange(of: session.pendingInviteCode, initial: true) { _, code in
            if code != nil { Task { await viewModel.consumeInvite() } }
            if viewModel.invitedCode != nil, !viewModel.canStart { isUsernameFocused = true }
        }
        .sheet(isPresented: $viewModel.isJoinSheetPresented) {
            JoinRoomSheet(viewModel: viewModel)
        }
        #if DEBUG
        .sheet(isPresented: $isShowingDebugSettings, onDismiss: { devSwitchRefresh += 1 }) { DebugSettingsView() }
        #endif
    }

    private var title: some View {
        Text("Chain of Command")
            .font(.largeTitle.bold())
            .multilineTextAlignment(.center)
            .padding(.top, 48)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("root.title")
            #if DEBUG
            .onLongPressGesture { isShowingDebugSettings = true }
            .accessibilityHint("Long-press to open debug settings")
            #endif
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
            if let hint = viewModel.inviteHint {
                Label(hint, systemImage: "envelope.open")
                    .font(.footnote.bold())
                    .foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("title.inviteHint")
            }
            if let message = viewModel.usernameMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("title.usernameMessage")
            }
        }
    }

    /// Rooms this phone was in recently. Rejoin gets the old seat back if the
    /// room still has it (a paused game included), or joins its lobby.
    private var recentRooms: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent rooms").font(.headline)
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
                Task { await viewModel.joinGameTapped() }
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

/// One recent room: its code, the name used there, and Rejoin.
private struct RecentRoomRow: View {
    let room: RecentRoom
    let isRejoining: Bool
    let canRejoin: Bool
    let rejoin: () -> Void
    let forget: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(room.code)
                    .font(.title3.monospaced().bold())
                    .accessibilityLabel("Room \(room.code.map(String.init).joined(separator: " "))")
                Text("as \(room.username) · \(room.lastJoined, format: .relative(presentation: .named))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: rejoin) {
                HStack(spacing: 6) {
                    if isRejoining { ProgressView() }
                    Text("Rejoin")
                }
            }
            .buttonStyle(.bordered)
            .disabled(!canRejoin)
            .accessibilityIdentifier("title.rejoin.\(room.code)")
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button("Remove from list", systemImage: "trash", role: .destructive, action: forget)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Remove from list", forget)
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
