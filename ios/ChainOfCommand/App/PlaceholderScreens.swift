import ChainCore
import SwiftUI

// Placeholders until the real screens land: Title (#13), Lobby (#14),
// Seating (#16). Each only reads the session and calls its intents.

/// Stand-in for the Title screen (#13). Long-press the title for Debug Settings.
struct TitlePlaceholderView: View {
    #if DEBUG
    @State private var isShowingDebugSettings = false
    #endif

    var body: some View {
        Text("Chain of Command")
            .font(.largeTitle.bold())
            .accessibilityIdentifier("root.title")
            #if DEBUG
            .onLongPressGesture { isShowingDebugSettings = true }
            .accessibilityHint("Long-press to open debug settings")
            .sheet(isPresented: $isShowingDebugSettings) { DebugSettingsView() }
            #endif
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Stand-in for the Lobby screen (#14).
struct LobbyPlaceholderView: View {
    @Environment(GameSession.self) private var session

    var body: some View {
        VStack(spacing: 16) {
            Text("Lobby").font(.title.bold())
            Text(session.room?.code ?? "").font(.largeTitle.monospaced())
            LeaveRoomButton()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Stand-in for the Seating screen (#16).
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

#Preview("Lobby placeholder") { LobbyPlaceholderView().environment(GameSession.preview(.lobby)) }
