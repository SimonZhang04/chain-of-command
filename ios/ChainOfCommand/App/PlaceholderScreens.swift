import ChainCore
import SwiftUI

/// Stand-in for the Seating screen until #16. Only reads the session and
/// calls its intents.
struct SeatingPlaceholderView: View {
    var body: some View {
        VStack(spacing: 16) {
            Text("Seating").font(.title.bold())
            LeaveRoomButton()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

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

#Preview("Seating placeholder") { SeatingPlaceholderView().environment(GameSession.preview(.seating)) }
