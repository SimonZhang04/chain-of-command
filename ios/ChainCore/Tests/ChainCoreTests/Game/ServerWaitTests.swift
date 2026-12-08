import Foundation
import Testing
@testable import ChainCore

@Suite("Server wake-up URL")
struct ServerWakeUpTests {
    @Test("The health check is the WebSocket host's /healthz over HTTP(S)", arguments: [
        ("wss://chain-of-command-g8pw.onrender.com/ws", "https://chain-of-command-g8pw.onrender.com/healthz"),
        ("ws://192.168.1.20:8080/ws", "http://192.168.1.20:8080/healthz"),
        ("ws://localhost:8080/ws?x=1", "http://localhost:8080/healthz"),
    ])
    func healthURL(server: String, expected: String) {
        #expect(ServerWakeUp.healthURL(for: URL(string: server)!)?.absoluteString == expected)
    }

    @Test("Non-WebSocket URLs get no health check")
    func otherSchemes() {
        #expect(ServerWakeUp.healthURL(for: URL(string: "https://example.com/ws")!) == nil)
    }
}

@MainActor
@Suite("Waiting for a slow server", .timeLimit(.minutes(1)))
struct SlowServerTests {
    let connection = FakeServerConnection()

    func makeSession() -> GameSession {
        GameSession(makeConnection: { [connection] in connection },
                    serverURL: { URL(string: "ws://localhost:8080/ws")! })
    }

    /// Lets the session's tasks run until `condition` holds.
    func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { await Task.yield() }
    }

    @Test("Hosting while the server starts up reports waiting, then sends once connected")
    func waitsThenSends() async {
        connection.holdsConnect = true
        let session = makeSession()
        let host = Task { await session.host(username: "Bob") }
        await waitUntil { connection.isHoldingConnect }
        #expect(session.isWaitingForConnection)
        #expect(connection.sentMessages.isEmpty)

        connection.finishConnect()
        await host.value
        #expect(!session.isWaitingForConnection)
        #expect(connection.sentMessages.count == 1)
    }

    @Test("Cancel while waiting clears the request, closes the socket and shows no error")
    func cancel() async {
        connection.holdsConnect = true
        let session = makeSession()
        let host = Task { await session.host(username: "Bob") }
        await waitUntil { connection.isHoldingConnect }

        session.cancelPendingRequest()
        #expect(session.pendingRequest == nil)
        #expect(!session.isWaitingForConnection)
        #expect(connection.disconnectCount == 1)

        connection.finishConnect() // the old attempt finishes late
        await host.value
        #expect(session.lastError == nil)
        #expect(session.pendingRequest == nil)
        #expect(connection.sentMessages.isEmpty)
    }

    @Test("The title screen's waiting state and Cancel follow the session")
    func titleViewModel() async {
        connection.holdsConnect = true
        let session = makeSession()
        let vm = TitleViewModel(session: session, defaults: UserDefaults(suiteName: "SlowServer-\(UUID())")!)
        vm.username = "Bob"
        let host = Task { await vm.host() }
        await waitUntil { connection.isHoldingConnect }
        #expect(vm.isWaitingForServer)

        vm.cancelWaitingForServer()
        #expect(!vm.isWaitingForServer)
        #expect(!vm.isBusy)
        connection.finishConnect()
        await host.value
    }
}

@MainActor
@Suite("Open recent rooms")
struct OpenRecentRoomsTests {
    let store: RecentRoomsStore = {
        let name = "OpenRooms-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return RecentRoomsStore(defaults: defaults)
    }()

    func makeSession() -> GameSession {
        GameSession(makeConnection: { FakeServerConnection() },
                    serverURL: { URL(string: "ws://localhost:8080/ws")! },
                    recentRooms: store)
    }

    @Test("Only the rooms the server says are open are listed, once it has answered")
    func filters() async {
        store.record(code: "KXQT", username: "Bob", sessionToken: "s1")
        store.record(code: "MBRZ", username: "Bob", sessionToken: nil)
        var asked: [RecentRoom] = []
        let vm = TitleViewModel(session: makeSession(), checkOpenRooms: { rooms in
            asked = rooms
            return ["KXQT"]
        })
        #expect(vm.recentRooms.isEmpty) // not checked yet
        await vm.refreshOpenRooms()
        #expect(asked.map(\.code) == ["MBRZ", "KXQT"])
        #expect(asked.map(\.sessionToken) == [nil, "s1"])
        #expect(vm.recentRooms.map(\.code) == ["KXQT"])
    }

    @Test("If the server can't be reached, every recent room is listed")
    func unreachable() async {
        store.record(code: "KXQT", username: "Bob", sessionToken: "s1")
        let vm = TitleViewModel(session: makeSession(), checkOpenRooms: { _ in throw URLError(.notConnectedToInternet) })
        await vm.refreshOpenRooms()
        #expect(vm.recentRooms.map(\.code) == ["KXQT"])
    }

    @Test("The check goes to /rooms/open on the game server")
    func url() {
        #expect(OpenRoomsCheck.url(for: URL(string: "wss://chain-of-command-g8pw.onrender.com/ws")!)?.absoluteString
                == "https://chain-of-command-g8pw.onrender.com/rooms/open")
    }

    @Test("The request lists each code with its session token, if any")
    func requestBody() throws {
        let body = try JSONEncoder().encode(OpenRoomsCheck.Request(rooms: [
            .init(code: "KXQT", sessionToken: "s1"), .init(code: "MBRZ", sessionToken: nil),
        ]))
        let json = try JSONSerialization.jsonObject(with: body) as? [String: [[String: String]]]
        #expect(json == ["rooms": [["code": "KXQT", "sessionToken": "s1"], ["code": "MBRZ"]]])
    }
}
