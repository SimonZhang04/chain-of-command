import ChainCore
import SwiftUI

/// Enter a room code to join (#13). Server errors for the join show inline.
///
/// The sheet is exactly as tall as its contents, so with the keyboard up the
/// Join button sits just above it instead of a half-screen sheet leaving a
/// gap.
struct JoinRoomSheet: View {
    @Bindable var viewModel: TitleViewModel
    @FocusState private var isCodeFocused: Bool
    @Environment(\.dismiss) private var dismiss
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
        .onAppear { isCodeFocused = true }
        // Grows when an error line appears; capped by the system at full height.
        .presentationDetents([.height(headerHeight + formHeight)])
        .presentationDragIndicator(.hidden)
    }

    /// Title and Cancel, laid out like an inline navigation bar.
    private var header: some View {
        ZStack {
            Text("Join Game").font(.headline).accessibilityAddTraits(.isHeader)
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 4)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Enter the 4-letter code shown on the host's phone.")
                .foregroundStyle(.secondary)

            TextField("CODE", text: $viewModel.joinCode)
                .font(.largeTitle.monospaced())
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.join)
                .focused($isCodeFocused)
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
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }
}

#Preview {
    JoinRoomSheet(viewModel: TitleViewModel(session: .preview(.title)))
}
