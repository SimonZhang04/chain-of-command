import Testing
@testable import ChainCore

struct ScreenTests {
    @Test func keepsScreenAwakeOnlyInARoom() {
        let bob = PlayerInfo(id: "b", username: "Bob", isHost: false, connected: false)
        #expect(!Screen.title.keepsScreenAwake)
        #expect(Screen.lobby.keepsScreenAwake)
        #expect(Screen.seating.keepsScreenAwake)
        #expect(Screen.paused(missing: [bob]).keepsScreenAwake)
        #expect(Screen.unsupportedPhase("role_reveal").keepsScreenAwake)
    }
}
