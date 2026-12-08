import Foundation
import Testing
@testable import ChainCore

/// A fresh, empty UserDefaults for one test.
private func freshDefaults() -> UserDefaults {
    let name = "RecentRoomsTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@MainActor
@Suite("RecentRoomsStore")
struct RecentRoomsStoreTests {
    final class Clock {
        var now = Date(timeIntervalSince1970: 1_000_000)
    }

    @Test("Newest first, one entry per code, at most five, saved across launches")
    func recordsAndPersists() {
        let defaults = freshDefaults()
        let clock = Clock()
        let store = RecentRoomsStore(defaults: defaults, now: { clock.now })
        for code in ["AAAA", "BBBB", "CCCC", "DDDD", "EEEE", "FFFF"] {
            clock.now += 60
            store.record(code: code, username: "Al", sessionToken: "t-\(code)")
        }
        clock.now += 60
        store.record(code: "CCCC", username: "Al2", sessionToken: "new")
        #expect(store.rooms.map(\.code) == ["CCCC", "FFFF", "EEEE", "DDDD", "BBBB"])
        #expect(store.rooms[0].username == "Al2" && store.rooms[0].sessionToken == "new")

        let relaunched = RecentRoomsStore(defaults: defaults, now: { clock.now })
        #expect(relaunched.rooms == store.rooms)
    }

    @Test("Forgetting a session keeps the room; remove drops it")
    func forgetAndRemove() {
        let store = RecentRoomsStore(defaults: freshDefaults())
        store.record(code: "AAAA", username: "Al", sessionToken: "t")
        store.record(code: "BBBB", username: "Al", sessionToken: "t")
        store.forgetSession(code: "AAAA")
        #expect(store.rooms.first { $0.code == "AAAA" }?.sessionToken == nil)
        store.remove(code: "BBBB")
        #expect(store.rooms.map(\.code) == ["AAAA"])
    }

    @Test("Rooms older than a day are hidden, and dropped on the next launch")
    func expires() {
        let defaults = freshDefaults()
        let clock = Clock()
        let store = RecentRoomsStore(defaults: defaults, now: { clock.now })
        store.record(code: "OLDD", username: "Al", sessionToken: "t")
        clock.now += RecentRoomsStore.maxAge + 1
        #expect(store.visibleRooms.isEmpty)
        #expect(RecentRoomsStore(defaults: defaults, now: { clock.now }).rooms.isEmpty)
    }
}

@MainActor
@Suite("Recent rooms in the session", .timeLimit(.minutes(1)))
struct RecentRoomsSessionTests {
    private let connection = FakeServerConnection()
    private let store = RecentRoomsStore(defaults: freshDefaults())

    func makeSession() -> GameSession {
        GameSession(
            makeConnection: { [connection] in connection },
            serverURL: { URL(string: "ws://localhost:8080/ws")! },
            sleep: { _ in },
            recentRooms: store)
    }

    /// A session in a room (joined as Bob).
    func joinedSession(phase: Phase = .lobby) async -> GameSession {
        let session = makeSession()
        await session.join(code: "KXQT", username: "Bob")
        session.handle(TestRooms.joined(TestRooms.room(phase: phase), as: "b"))
        return session
    }

    @Test("Joining records the room with this player's name and session key")
    func recordsOnJoin() async {
        _ = await joinedSession()
        #expect(store.rooms.map(\.code) == ["KXQT"])
        #expect(store.rooms[0].username == "Bob")
        #expect(store.rooms[0].sessionToken == "secret")
    }

    @Test("Leaving a lobby keeps the room without its key; leaving a started game drops it")
    func leaving() async {
        let lobby = await joinedSession()
        await lobby.leave()
        #expect(store.rooms.map(\.code) == ["KXQT"])
        #expect(store.rooms[0].sessionToken == nil)

        let game = await joinedSession(phase: .seating)
        await game.leave()
        #expect(store.rooms.isEmpty)
    }

    @Test("A closed room is dropped")
    func roomClosed() async {
        let session = await joinedSession()
        session.handle(.roomClosed(.init(reason: .hostLeft)))
        #expect(store.rooms.isEmpty)
    }

    @Test("Joining a room this phone still holds a seat in takes that seat back, not a new one by name")
    func joinReclaimsHeldSeat() async {
        store.record(code: "KXQT", username: "Bob", sessionToken: "secret")
        let session = makeSession()
        let defaults = freshDefaults()
        defaults.set("Bob", forKey: TitleViewModel.lastUsernameKey)
        let vm = TitleViewModel(session: session, defaults: defaults)

        vm.openJoinSheet()
        vm.joinCode = "KXQT"
        await vm.join()
        #expect(connection.sentMessages == [.resumeSession(.init(sessionToken: "secret"))])
        #expect(vm.isJoining)

        // An error shows inline in the sheet, like a normal join's.
        session.handle(.error(.init(code: .roomFull, message: "raw", requestId: nil)))
        #expect(vm.joinErrorMessage != nil)
        #expect(session.lastError?.request == .rejoinRoom)
    }

    @Test("Joining another room by code still joins by name")
    func joinOtherRoomByName() async {
        store.record(code: "KXQT", username: "Bob", sessionToken: "secret")
        let session = makeSession()
        let defaults = freshDefaults()
        defaults.set("Bob", forKey: TitleViewModel.lastUsernameKey)
        let vm = TitleViewModel(session: session, defaults: defaults)
        vm.joinCode = "MBRZ"
        await vm.join()
        #expect(connection.sentMessages == [.joinRoom(.init(roomCode: "MBRZ", username: "Bob"))])
    }

    @Test("Rejoin with a key resumes the seat, even in a started game")
    func rejoinResumes() async {
        store.record(code: "KXQT", username: "Bob", sessionToken: "secret")
        let session = makeSession()
        await session.rejoin(store.rooms[0])
        #expect(connection.sentMessages == [.resumeSession(.init(sessionToken: "secret"))])
        #expect(session.pendingRequest == .rejoinRoom)

        session.handle(TestRooms.joined(TestRooms.room(phase: .seating), as: "b"))
        #expect(session.room?.code == "KXQT")
        #expect(session.pendingRequest == nil)
        #expect(store.rooms[0].sessionToken == "secret")
    }

    @Test("If the seat is gone, Rejoin falls back to joining the lobby by code")
    func rejoinFallsBackToJoin() async {
        store.record(code: "KXQT", username: "Bob", sessionToken: "old")
        let session = makeSession()
        await session.rejoin(store.rooms[0])
        session.handle(.error(.init(code: .sessionNotFound, message: "raw", requestId: "c-1")))

        await waitUntil { connection.sentMessages.count == 2 }
        #expect(connection.sentMessages.last == .joinRoom(.init(roomCode: "KXQT", username: "Bob")))
        #expect(session.pendingRequest == .rejoinRoom)
        #expect(session.lastError == nil) // no "lost your place" alert: still trying
        #expect(store.rooms[0].sessionToken == nil)

        session.handle(.roomJoined(.init(playerId: "b2", sessionToken: "fresh", room: TestRooms.room(
            players: [TestRooms.host, PlayerInfo(id: "b2", username: "Bob", isHost: false, connected: true)]))))
        #expect(session.room?.code == "KXQT")
        #expect(store.rooms[0].sessionToken == "fresh")
    }

    @Test("Rejoin into a room that's gone, or a game that started without us, removes it and says why",
          arguments: [ProtocolErrorCode.roomNotFound, .gameInProgress])
    func rejoinFails(code: ProtocolErrorCode) async {
        store.record(code: "KXQT", username: "Bob", sessionToken: nil)
        let session = makeSession()
        await session.rejoin(store.rooms[0])
        #expect(connection.sentMessages == [.joinRoom(.init(roomCode: "KXQT", username: "Bob"))])

        session.handle(.error(.init(code: code, message: "raw", requestId: "c-1")))
        #expect(store.rooms.isEmpty)
        #expect(session.pendingRequest == nil)
        #expect(session.lastError?.message == UserFacingError.message(for: code))
        #expect(session.lastError?.request == .rejoinRoom)
    }

    @Test("A failed resume after a dropped socket forgets the key")
    func reconnectRejected() async {
        let session = await joinedSession()
        connection.drop(URLError(.networkConnectionLost))
        await waitUntil { session.isReconnecting }
        session.handle(.error(.init(code: .sessionNotFound, message: "raw", requestId: nil)))
        #expect(store.rooms.first?.sessionToken == nil)
    }

    @Test("The Leave confirmation explains what leaving does in each phase")
    func leaveMessages() async {
        let host = makeSession()
        await host.host(username: "Alice")
        host.handle(TestRooms.joined(TestRooms.room(), as: "h"))
        #expect(host.leaveConfirmationMessage == "Bob will become the host.")

        let guest = await joinedSession()
        #expect(guest.leaveConfirmationMessage == "You'll leave this room.")

        let playing = await joinedSession(phase: .seating)
        #expect(playing.leaveConfirmationMessage == "The game will stop for everyone, and you won't be able to come back to it.")

        let paused = makeSession()
        await paused.join(code: "KXQT", username: "Bob")
        paused.handle(TestRooms.joined(TestRooms.room(phase: .seating, players: [
            PlayerInfo(id: "h", username: "Alice", isHost: true, connected: false), TestRooms.bob,
        ]), as: "b"))
        #expect(paused.leaveConfirmationMessage == "You won't be able to come back to this game.")
    }
}

@MainActor
@Suite("Title screen: recent rooms", .timeLimit(.minutes(1)))
struct TitleRecentRoomsTests {
    private let connection = FakeServerConnection()

    @Test("Lists recent rooms; Rejoin works without a name typed and shows progress on that row")
    func rejoinFromTitle() async {
        let store = RecentRoomsStore(defaults: freshDefaults())
        store.record(code: "AAAA", username: "Al", sessionToken: "t1")
        store.record(code: "BBBB", username: "Al", sessionToken: "t2")
        let session = GameSession(
            makeConnection: { [connection] in connection },
            serverURL: { URL(string: "ws://localhost:8080/ws")! },
            recentRooms: store)
        let vm = TitleViewModel(session: session, defaults: freshDefaults())
        #expect(vm.recentRooms.map(\.code) == ["BBBB", "AAAA"])
        #expect(!vm.canStart) // no name typed
        #expect(vm.canRejoin)

        await vm.rejoin(vm.recentRooms[1])
        #expect(connection.sentMessages == [.resumeSession(.init(sessionToken: "t1"))])
        #expect(vm.isRejoining(vm.recentRooms[1]))
        #expect(!vm.isRejoining(vm.recentRooms[0]))
        #expect(!vm.canRejoin) // one request at a time

        vm.forget(vm.recentRooms[0])
        #expect(vm.recentRooms.map(\.code) == ["AAAA"])
    }
}
