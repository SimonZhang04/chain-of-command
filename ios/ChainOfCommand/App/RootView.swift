import ChainCore
import SwiftUI

/// Shows the screen for the session's current state (`GameSession.screen`).
/// Navigation happens only here: when the server's snapshot changes phase,
/// every phone switches screens together. Views hold no game logic.
struct RootView: View {
    @Environment(GameSession.self) private var session

    var body: some View {
        content
            .animation(.default, value: session.screen)
            .overlay(alignment: .top) {
                if session.isReconnecting {
                    ReconnectingBanner()
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.default, value: session.isReconnecting)
            // Invite links (https://<host>/join/CODE), via Associated Domains.
            .onOpenURL { session.handleOpenURL($0) }
            .alert(
                "Chain of Command",
                isPresented: Binding(
                    get: { session.alertError != nil },
                    set: { if !$0 { session.lastError = nil } }
                ),
                presenting: session.alertError
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { error in
                Text(error.message)
            }
    }

    @ViewBuilder private var content: some View {
        switch session.screen {
        case .title:
            TitleView(session: session)
        case .lobby:
            LobbyView(session: session)
        case .seating:
            SeatingView(session: session)
        case .paused(let missing):
            PausedGameView(missing: missing)
        case .unsupportedPhase:
            UnsupportedPhaseView()
        }
    }
}

#Preview("Title") { RootView().environment(GameSession.preview(.title)) }
#Preview("Lobby") { RootView().environment(GameSession.preview(.lobby)) }
#Preview("Seating") { RootView().environment(GameSession.preview(.seating)) }
#Preview("Paused") { RootView().environment(GameSession.preview(.paused)) }
#Preview("Unsupported phase") { RootView().environment(GameSession.preview(.unsupportedPhase)) }
