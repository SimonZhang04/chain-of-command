import ChainCore
import SwiftUI

/// Enter a room code to join (#13). Server errors for the join show inline.
///
/// The sheet is exactly as tall as its contents, so with the keyboard up the
/// Join button sits just above it instead of a half-screen sheet leaving a
/// gap. There's no Cancel button: swipe the sheet down (or tap above it) to
/// close it, which the drag indicator hints at.
///
/// Opened by an invite link before the player has a name, it comes with the
/// code filled in and asks for the name first.
struct JoinRoomSheet: View {
    @Bindable var viewModel: TitleViewModel
    private enum Field { case name, code }
    @FocusState private var focus: Field?
    /// Height of the header and the form, measured, for the sheet's detent.
    @State private var headerHeight: CGFloat = 56
    @State private var formHeight: CGFloat = 260

    var body: some View {
        VStack(spacing: 0) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            ScrollView {
                form
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { formHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onAppear { focus = viewModel.joinSheetAsksForName ? .name : .code }
        // Grows when an error line appears; capped by the system at full height.
        .presentationDetents([.height(headerHeight + formHeight)])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        Text("Join Game")
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity)
            .padding(.top, 20) // clears the drag indicator
            .padding(.bottom, 4)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            if viewModel.joinSheetAsksForName {
                Text("You're invited to join this game. Enter your name to join.")
                    .foregroundStyle(.secondary)
                nameField
            } else {
                Text("Enter the 4-letter code shown on the host's phone.")
                    .foregroundStyle(.secondary)
            }

            TextField("CODE", text: $viewModel.joinCode)
                .font(.largeTitle.monospaced())
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.join)
                .focused($focus, equals: .code)
                .onChange(of: viewModel.joinCode) { viewModel.joinCodeEdited() }
                .onSubmit { Task { await viewModel.join() } }
                .accessibilityLabel("Room code")
                .accessibilityIdentifier("join.code")

            if let error = viewModel.joinErrorMessage {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("join.error")
            }

            Button {
                Task { await viewModel.join() }
            } label: {
                HStack {
                    if viewModel.isJoining { ProgressView() }
                    Text("Join")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!viewModel.canSubmitJoin)
            .accessibilityIdentifier("join.submit")

            ServerWakingNotice(viewModel: viewModel)
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    /// Same rules and saved name as the Title screen's field.
    private var nameField: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Your name", text: $viewModel.username)
                .textFieldStyle(.roundedBorder)
                .textContentType(.nickname)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.join)
                .focused($focus, equals: .name)
                .onSubmit { Task { await viewModel.join() } }
                .accessibilityLabel("Your name")
                .accessibilityIdentifier("join.username")
            if let message = viewModel.usernameMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("join.usernameMessage")
            }
        }
    }
}

#Preview {
    JoinRoomSheet(viewModel: TitleViewModel(session: .preview(.title)))
}
