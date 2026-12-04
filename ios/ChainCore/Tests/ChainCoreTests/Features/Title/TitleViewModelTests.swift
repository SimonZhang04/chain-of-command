import Foundation
import Testing
@testable import ChainCore

@MainActor
@Suite("TitleViewModel")
struct TitleViewModelTests {
    private let defaults: UserDefaults
    private let session: GameSession
    private let holder: ConnectionHolder

    @MainActor
    final class ConnectionHolder {
        var made: [FakeServerConnection] = []
        var latest: FakeServerConnection { made.last! }
    }

    init() {
        let suite = "TitleViewModelTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let holder = ConnectionHolder()
        self.holder = holder
        session = GameSession(
            makeConnection: {
                let connection = FakeServerConnection()
                holder.made.append(connection)
                return connection
            },
            serverURL: { URL(string: "ws://localhost:8080/ws")! })
    }

    private func makeViewModel() -> TitleViewModel {
        TitleViewModel(session: session, defaults: defaults)
    }

    @Test("Buttons are disabled for invalid names and enabled for valid ones")
    func buttonsFollowValidation() {
        let vm = makeViewModel()
        for invalid in ["", "   ", "Abcdefghijklmnopq", "Bob!"] {
            vm.username = invalid
            #expect(!vm.canStart, "\(invalid.debugDescription) should disable Host/Join")
            #expect(vm.usernameMessage != nil)
        }
        vm.username = "Alice"
        #expect(vm.canStart)
        #expect(vm.usernameMessage == nil)
    }

    @Test("Host sends create_room with the trimmed name and shows loading until room_joined")
    func host() async {
        let vm = makeViewModel()
        vm.username = "  Alice  "
        await vm.host()
        #expect(holder.latest.sentMessages == [.createRoom(.init(username: "Alice"))])
        #expect(vm.isHosting)
        #expect(!vm.canStart, "buttons disabled while loading")

        session.handle(TestRooms.joined(TestRooms.room(), as: "h"))
        #expect(!vm.isHosting)
        #expect(session.screen == .lobby)
    }

    @Test("Host does nothing for an invalid name")
    func hostInvalid() async {
        let vm = makeViewModel()
        vm.username = "Bob!"
        await vm.host()
        #expect(holder.made.isEmpty)
    }

    @Test("Join code is normalized as it's typed; Join needs 4 valid characters")
    func joinCode() {
        let vm = makeViewModel()
        vm.username = "Bob"
        vm.openJoinSheet()
        vm.joinCode = "kx"
        #expect(vm.joinCode == "KX")
        #expect(!vm.canSubmitJoin)
        vm.joinCode = "kx q1Ti"
        #expect(vm.joinCode == "KXQT")
        #expect(vm.canSubmitJoin)
    }

    @Test("Join sends join_room with the code and trimmed name")
    func join() async {
        let vm = makeViewModel()
        vm.username = "Bob "
        vm.openJoinSheet()
        vm.joinCode = "KXQT"
        await vm.join()
        #expect(holder.latest.sentMessages == [.joinRoom(.init(roomCode: "KXQT", username: "Bob"))])
        #expect(vm.isJoining)
    }

    @Test("Join server errors show inline with the spec's messages, clear loading, and skip the root alert",
          arguments: [
              (ProtocolErrorCode.roomNotFound, "No room with that code."),
              (.roomFull, "That room is full."),
              (.gameInProgress, "That game has already started."),
              (.usernameTaken, "Someone in that room already uses this name."),
          ])
    func joinErrors(code: ProtocolErrorCode, message: String) async {
        let vm = makeViewModel()
        vm.username = "Bob"
        vm.openJoinSheet()
        vm.joinCode = "QQQQ"
        await vm.join()
        session.handle(.error(.init(code: code, message: "raw", requestId: "c-1")))

        #expect(vm.joinErrorMessage == message)
        #expect(!vm.isJoining, "loading clears on error")
        #expect(vm.canSubmitJoin, "can retry")
        #expect(session.alertError == nil, "shown inline, not as the root alert")

        vm.joinCodeEdited()
        #expect(vm.joinErrorMessage == nil, "editing the code clears it")
    }

    @Test("Closing the sheet stops inline handling and clears a join error")
    func closeSheet() async {
        let vm = makeViewModel()
        vm.username = "Bob"
        vm.openJoinSheet()
        vm.joinCode = "QQQQ"
        await vm.join()
        session.handle(.error(.init(code: .roomNotFound, message: "raw", requestId: "c-1")))
        vm.isJoinSheetPresented = false
        #expect(session.lastError == nil)
        #expect(session.inlineErrorRequests.isEmpty)
    }

    @Test("Host errors go to the root alert, and loading clears")
    func hostError() async {
        let vm = makeViewModel()
        vm.username = "Alice"
        await vm.host()
        session.handle(.error(.init(code: .invalidUsername, message: "raw", requestId: "c-1")))
        #expect(!vm.isHosting)
        #expect(session.alertError?.code == .invalidUsername)
    }

    @Test("The last valid username persists across view-model instances")
    func persistence() async {
        #expect(makeViewModel().username == "")
        let first = makeViewModel()
        first.username = "  Carol "
        await first.host()
        #expect(makeViewModel().username == "Carol")

        // An invalid name is never saved.
        let second = makeViewModel()
        second.username = "Bob!"
        await second.host()
        #expect(makeViewModel().username == "Carol")
    }
}
