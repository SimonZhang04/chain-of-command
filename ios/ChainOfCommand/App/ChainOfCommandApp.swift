import ChainCore
import SwiftUI

@main
struct ChainOfCommandApp: App {
    /// The one game session for the app's lifetime, shared with every screen.
    @State private var session = GameSession(
        makeConnection: { WebSocketServerConnection() },
        serverURL: { AppBuild.serverURL }
    )

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
        }
    }
}
