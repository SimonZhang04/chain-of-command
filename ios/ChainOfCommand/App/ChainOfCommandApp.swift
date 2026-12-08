import ChainCore
import SwiftUI

@main
struct ChainOfCommandApp: App {
    /// The one game session for the app's lifetime, shared with every screen.
    @State private var session: GameSession
    /// Runs this phone's side of seat detection (#17). Lives as long as the
    /// session, not the seating screen, so it can react to pauses.
    @State private var detection: DetectionCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasInBackground = false

    init() {
        let session = GameSession(
            makeConnection: { WebSocketServerConnection() },
            serverURL: { AppBuild.serverURL },
            recentRooms: RecentRoomsStore(defaults: .standard),
            joinLink: JoinLink(infoDictionary: Bundle.main.infoDictionary)
        )
        _session = State(initialValue: session)
        _detection = State(initialValue: DetectionCoordinator(session: session) { localPlayerID in
            RangingServiceFactory.make(localPlayerID: localPlayerID)
        })
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(detection)
                // Don't auto-lock while in a room (see `Screen.keepsScreenAwake`).
                // iOS honours this only while the app is in the foreground.
                .onChange(of: session.screen.keepsScreenAwake, initial: true) { _, awake in
                    UIApplication.shared.isIdleTimerDisabled = awake
                }
                .task { await DebugTools.shared.detectTestFlight() }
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
