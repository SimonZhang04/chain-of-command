import ChainCore
import SwiftUI

/// Shown when the server reports a phase this app version doesn't know
/// (PROTOCOL.md §3: decode it, show a neutral placeholder).
struct UnsupportedPhaseView: View {
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "arrow.down.app")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Update required")
                .font(.title.bold())
            Text("This game needs a newer version of the app.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            LeaveRoomButton()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("unsupported.screen")
    }
}

#Preview {
    UnsupportedPhaseView().environment(GameSession.preview(.unsupportedPhase))
}
