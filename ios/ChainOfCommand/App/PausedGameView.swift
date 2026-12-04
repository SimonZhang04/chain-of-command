import ChainCore
import SwiftUI

/// Shown on every phone when a started game is paused because someone
/// disconnected (PROTOCOL.md §7.3). Until mid-game reconnect exists, the
/// pause can't end, so the only action is to leave.
struct PausedGameView: View {
    let missing: [PlayerInfo]

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "pause.circle")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Game paused")
                .font(.title.bold())
            Text("\(ListFormatter.localizedString(byJoining: missing.map(\.username))) left the game.")
                .font(.headline)
            Text("This version can't bring players back into a game that has started. Leave to start a new one.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            LeaveRoomButton()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("paused.screen")
    }
}

#Preview {
    PausedGameView(missing: [PlayerInfo(id: "d", username: "Dave", isHost: false, connected: false)])
        .environment(GameSession.preview(.paused))
}
