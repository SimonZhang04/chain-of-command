#if DEBUG
import ChainCore
import SwiftUI

/// Debug-only server switch on the home screen: a small grey "Server: Local"
/// line that opens a menu (Local / Render). Picks which server the next
/// host/join connects to. Stored as the Debug server override (the same one
/// Debug Settings edits), so it lasts across launches. Compiled out of
/// Release builds.
struct DevServerSwitch: View {
    /// Greyed out while a request is in flight.
    let isDisabled: Bool
    @State private var server = AppConfig.devServer()

    var body: some View {
        Menu {
            Picker("Server", selection: selection) {
                Label("Local", systemImage: "laptopcomputer").tag(AppConfig.DevServer.local)
                Label("Render", systemImage: "cloud").tag(AppConfig.DevServer.hosted)
            }
            Text(AppBuild.serverURL.absoluteString)
        } label: {
            HStack(spacing: 3) {
                Text("Server: \(serverName)")
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .disabled(isDisabled || AppConfig.hostedServerURL() == nil)
        .accessibilityLabel("Dev server, \(serverName)")
        .accessibilityIdentifier("title.devServer")
        .onAppear { server = AppConfig.devServer() }
    }

    /// A custom override (from Debug Settings) shows as neither; picking one
    /// replaces it.
    private var selection: Binding<AppConfig.DevServer> {
        Binding(
            get: { server == .hosted ? .hosted : .local },
            set: { new in
                AppConfig.selectDevServer(new)
                server = AppConfig.devServer()
            })
    }

    private var serverName: String {
        switch server {
        case .local: "Local"
        case .hosted: "Render"
        case .custom: "Custom"
        }
    }
}
#endif
