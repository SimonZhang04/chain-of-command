import Foundation
import Testing
@testable import ChainCore

@MainActor
@Suite("LobbyViewModel")
struct LobbyViewModelTests {
    @MainActor
    final class Holder {
        var made: [FakeServerConnection] = []
        var latest: FakeServerConnection { made.last! }
    }

    private let holder = Holder()

    private static func players(_ n: Int) -> [PlayerInfo] {
        (0..<n).map { PlayerInfo(id: "p\($0)", username: "Player \($0)", isHost: $0 == 0, connected: true) }
    }

    private static func room(players n: Int, minPlayers: Int = 2, maxPlayers: Int = 10, version: Int = 1, host: String = "p0") -> RoomState {
        RoomState(code: "KXQT", version: version, phase: .lobby, hostPlayerId: host,
                  minPlayers: minPlayers, maxPlayers: maxPlayers, players: players(n), seating: nil)
    }

    /// A session joined to `room` as `me`.
    private func session(_ room: RoomState, as me: String) async -> GameSession {
        let session = GameSession(
            makeConnection: { [holder] in
                let connection = FakeServerConnection()
                holder.made.append(connection)
                return connection
            },
            serverURL: { URL(string: "ws://localhost:8080/ws")! })
        await session.join(code: room.code, username: "x")
        session.handle(.roomJoined(.init(playerId: me, sessionToken: "t", room: room)))
        return session
    }

    @Test("The host sees Start; non-hosts see the waiting text")
    func hostOnlyStart() async {
        let host = LobbyViewModel(session: await session(Self.room(players: 3), as: "p0"))
        #expect(host.showsStartButton)
        let guest = LobbyViewModel(session: await session(Self.room(players: 3), as: "p1"))
        #expect(!guest.showsStartButton)
        #expect(!guest.canStart)
        #expect(guest.startHint == nil)
        #expect(guest.waitingText == "Waiting for the host to start…")
    }

    @Test("Start is enabled exactly at minPlayers, which comes from the snapshot", arguments: [2, 5])
    func startThreshold(minPlayers: Int) async {
        let short = LobbyViewModel(session: await session(Self.room(players: minPlayers - 1, minPlayers: minPlayers), as: "p0"))
        #expect(!short.canStart)
        #expect(short.startHint == "Need at least \(minPlayers) players")

        let enough = LobbyViewModel(session: await session(Self.room(players: minPlayers, minPlayers: minPlayers), as: "p0"))
        #expect(enough.canStart)
        #expect(enough.startHint == nil)
    }

    @Test("You and Host markers land on the right players, in join order; count text is correct")
    func rows() async {
        let vm = LobbyViewModel(session: await session(Self.room(players: 4, maxPlayers: 10), as: "p2"))
        #expect(vm.players.map(\.id) == ["p0", "p1", "p2", "p3"])
        #expect(vm.players.filter(\.isHost).map(\.id) == ["p0"])
        #expect(vm.players.filter(\.isYou).map(\.id) == ["p2"])
        #expect(vm.countText == "4 / 10")
        #expect(vm.code == "KXQT")
        #expect(vm.shareMessage == "Join my Chain of Command game: KXQT")
    }

    @Test("Start sends start_game with a pending state; not_enough_players surfaces as a message")
    func start() async {
        let session = await session(Self.room(players: 2), as: "p0")
        let vm = LobbyViewModel(session: session)
        await vm.startGame()
        #expect(holder.latest.sentMessages.last == .startGame)
        #expect(vm.isStarting)
        #expect(!vm.canStart, "no double-tap while pending")

        session.handle(.error(.init(code: .notEnoughPlayers, message: "raw", requestId: "c-2")))
        #expect(!vm.isStarting)
        #expect(session.alertError?.message == "Not enough players to start yet.")
    }

    @Test("Host controls follow host changes in every snapshot")
    func hostMigration() async {
        let session = await session(Self.room(players: 3), as: "p1")
        let vm = LobbyViewModel(session: session)
        #expect(!vm.showsStartButton)
        // p0 left; p1 is promoted (PROTOCOL.md §7.3).
        var promoted = Self.room(players: 3, version: 2, host: "p1")
        promoted.players.removeFirst()
        session.handle(.roomState(promoted))
        #expect(vm.showsStartButton)
        #expect(vm.canStart)
        #expect(vm.players.first?.isHost == true)
    }

    @Test("Leave confirmation names the next host, or says the room closes")
    func leaveMessage() async {
        let host = LobbyViewModel(session: await session(Self.room(players: 3), as: "p0"))
        #expect(host.leaveConfirmationMessage == "Player 1 will become the host.")
        let alone = LobbyViewModel(session: await session(Self.room(players: 1), as: "p0"))
        #expect(alone.leaveConfirmationMessage == "You're the only player, so the room will close.")
        let guest = LobbyViewModel(session: await session(Self.room(players: 3), as: "p2"))
        #expect(guest.leaveConfirmationMessage == "You'll leave this room.")
    }

    @Test("Leave sends leave_room and returns to the title")
    func leave() async {
        let session = await session(Self.room(players: 2), as: "p1")
        await LobbyViewModel(session: session).leave()
        #expect(holder.latest.sentMessages.last == .leaveRoom)
        #expect(session.screen == .title)
    }
}
