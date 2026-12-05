import ChainCore
import SwiftUI

/// Leaves the room via `GameSession.leave()`.
struct LeaveRoomButton: View {
    @Environment(GameSession.self) private var session

    var body: some View {
        Button("Leave", role: .destructive) {
            Task { await session.leave() }
        }
        .accessibilityIdentifier("room.leave")
    }
}
