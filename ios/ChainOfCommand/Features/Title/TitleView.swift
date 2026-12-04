import ChainCore
import SwiftUI

/// The first screen: enter a name, then host a game or join one by code (#13).
/// All logic lives in `TitleViewModel`.
struct TitleView: View {
    @State private var viewModel: TitleViewModel
    @FocusState private var isUsernameFocused: Bool
    #if DEBUG
    @State private var isShowingDebugSettings = false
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
            }
            .padding(24)
            .frame(maxWidth: 500)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        // Joining succeeded (or the session changed screen): close the sheet
        // so its inline error handling doesn't outlive this screen.
        .onDisappear { viewModel.isJoinSheetPresented = false }
        .sheet(isPresented: $viewModel.isJoinSheetPresented) {
            JoinRoomSheet(viewModel: viewModel)
        }
        #if DEBUG
        .sheet(isPresented: $isShowingDebugSettings) { DebugSettingsView() }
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
            if let message = viewModel.usernameMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("title.usernameMessage")
            }
        }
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

#Preview {
    TitleView(session: .preview(.title))
}

#Preview("Largest text") {
    TitleView(session: .preview(.title))
        .dynamicTypeSize(.accessibility5)
}
