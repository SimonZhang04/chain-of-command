import ChainCore
import SwiftUI

/// Shown on every phone when a started game is paused because someone is
/// disconnected (PROTOCOL.md §7.3). A dropped player's phone resumes its seat
/// automatically (#41), which ends the pause. A player who pressed Leave
/// can't come back, so leaving stays available here.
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
            Text("Waiting for \(ListFormatter.localizedString(byJoining: missing.map(\.username))) to reconnect…")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("The game continues automatically when everyone is back. If someone left for good, leave to start a new game.")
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
