import ChainCore
import SwiftUI

@main
struct ChainOfCommandApp: App {
    /// The one game session for the app's lifetime, shared with every screen.
    @State private var session = GameSession(
        makeConnection: { WebSocketServerConnection() },
        serverURL: { AppBuild.serverURL }
    )
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasInBackground = false

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                wasInBackground = true
                session.enteredBackground()
            case .active where wasInBackground:
                // iOS usually closed the socket while we were away; get the
                // seat back right away instead of waiting to notice (#41).
                wasInBackground = false
                session.returnedToForeground()
            default:
                break
            }
        }
    }
}
