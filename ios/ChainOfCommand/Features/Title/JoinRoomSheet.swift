import ChainCore
import SwiftUI

/// Enter a room code to join (#13). Server errors for the join show inline.
struct JoinRoomSheet: View {
    @Bindable var viewModel: TitleViewModel
    @FocusState private var isCodeFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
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
                .padding(24)
            }
            .navigationTitle("Join Game")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear { isCodeFocused = true }
        }
        .presentationDetents([.medium, .large])
    }
}

#Preview {
    JoinRoomSheet(viewModel: TitleViewModel(session: .preview(.title)))
}
