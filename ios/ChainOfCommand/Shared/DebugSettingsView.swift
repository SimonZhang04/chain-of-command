import ChainCore
import SwiftUI

/// Debug settings, opened by long-pressing the title. Shown in Debug and
/// TestFlight builds (see `DebugTools`). The server sections are Debug-only:
/// TestFlight builds always use the hosted server, so there they're hidden.
struct DebugSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var draftURL: String = ""
    @State private var resolution = AppConfig.resolveServerURL(isDebugBuild: AppBuild.isDebug)
    @State private var validationError: String?

    @AppStorage(AppConfig.useSimulatedRangingKey) private var useSimulatedRanging = false

    var body: some View {
        NavigationStack {
            Form {
                if AppBuild.isDebug {
                    serverSections
                } else {
                    Section {
                        LabeledContent("Server", value: resolution.url.absoluteString)
                    } header: {
                        Text("Server")
                    } footer: {
                        Text("TestFlight builds always use the hosted server.")
                    }
                }

                Section {
                    Toggle("Use simulated ranging", isOn: $useSimulatedRanging)
                } header: {
                    Text("Ranging")
                } footer: {
                    Text("Fakes the distances between phones instead of measuring them. For testing only; takes effect from the next seat detection.")
                }
            }
            .navigationTitle("Debug Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear(perform: refresh)
        }
    }

    /// The active server and its override. Debug builds only.
    @ViewBuilder private var serverSections: some View {
        Section {
            LabeledContent("Active URL", value: resolution.url.absoluteString)
            LabeledContent("Source", value: sourceLabel)
        } header: {
            Text("Server")
        }

        Section {
            TextField("ws://192.168.1.20:8080/ws", text: $draftURL)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("debug.serverURLField")
            if let validationError {
                Text(validationError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Button("Save Override", action: save)
                .disabled(draftURL.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Reset to Default", role: .destructive, action: reset)
                .disabled(resolution.source != .debugOverride)
        } header: {
            Text("Server URL Override")
        } footer: {
            Text("Must be a ws:// or wss:// URL.")
        }
    }

    private var sourceLabel: String {
        switch resolution.source {
        case .debugOverride: "Debug override"
        case .infoPlist: "Info.plist (build config)"
        case .fallback: "Built-in fallback"
        }
    }

    private func save() {
        if AppConfig.setServerURLOverride(draftURL) {
            validationError = nil
            refresh()
        } else {
            validationError = "Not a valid ws:// or wss:// URL."
        }
    }

    private func reset() {
        AppConfig.clearServerURLOverride()
        validationError = nil
        refresh()
    }

    private func refresh() {
        resolution = AppConfig.resolveServerURL(isDebugBuild: AppBuild.isDebug)
        draftURL = UserDefaults.standard.string(forKey: AppConfig.serverURLOverrideKey) ?? ""
    }
}

#Preview {
    DebugSettingsView()
}
