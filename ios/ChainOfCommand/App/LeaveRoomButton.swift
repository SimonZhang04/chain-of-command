import ChainCore
import SwiftUI

/// Leaves the room via `GameSession.leave()`, after a confirmation with
/// Leave and Cancel. An alert rather than a confirmation dialog: on newer
/// iOS, dialogs anchored to a button hide their Cancel button.
struct LeaveRoomButton: View {
    var title = "Leave the room?"
    var identifier = "room.leave"
    @Environment(GameSession.self) private var session
    @State private var isConfirming = false

    var body: some View {
        Button("Leave", role: .destructive) { isConfirming = true }
            .accessibilityIdentifier(identifier)
            .alert(title, isPresented: $isConfirming) {
                Button("Leave", role: .destructive) {
                    Task { await session.leave() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(session.leaveConfirmationMessage)
            }
    }
}
