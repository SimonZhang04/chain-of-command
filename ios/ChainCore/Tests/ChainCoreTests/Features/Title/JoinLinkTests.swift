import Foundation
import Testing
@testable import ChainCore

@Suite("JoinLink")
struct JoinLinkTests {
    let link = JoinLink(host: "chain-of-command-g8pw.onrender.com")!

    @Test("Builds https://<host>/join/<CODE>")
    func builds() {
        #expect(link.url(for: "KXQT").absoluteString == "https://chain-of-command-g8pw.onrender.com/join/KXQT")
    }

    @Test("Reads the code back, upper-casing it and ignoring a trailing slash or query")
    func reads() {
        for raw in ["https://chain-of-command-g8pw.onrender.com/join/KXQT",
                    "https://chain-of-command-g8pw.onrender.com/join/kxqt",
                    "https://Chain-of-Command-G8PW.onrender.com/join/KXQT/",
                    "https://chain-of-command-g8pw.onrender.com/join/KXQT?from=share",
                    "chainofcommand://join/KXQT",
                    "chainofcommand://join/kxqt/"] {
            #expect(link.code(from: URL(string: raw)!) == "KXQT", "\(raw)")
        }
    }

    @Test("Rejects other hosts, schemes and paths, and invalid codes", arguments: [
        "https://example.com/join/KXQT",
        "http://chain-of-command-g8pw.onrender.com/join/KXQT",
        "otherapp://join/KXQT",
        "chainofcommand://room/KXQT",
        "chainofcommand://join",
        "chainofcommand://join/KXQO",
        "https://chain-of-command-g8pw.onrender.com/KXQT",
        "https://chain-of-command-g8pw.onrender.com/join",
        "https://chain-of-command-g8pw.onrender.com/join/KXQT/extra",
        "https://chain-of-command-g8pw.onrender.com/join/KXQ",
        "https://chain-of-command-g8pw.onrender.com/join/KXQTT",
        "https://chain-of-command-g8pw.onrender.com/join/KXQO", // O isn't in the alphabet
        "https://chain-of-command-g8pw.onrender.com/join/KX-QT",
    ])
    func rejects(raw: String) {
        #expect(link.code(from: URL(string: raw)!) == nil)
    }

    @Test("A missing or unexpanded host turns links off", arguments: [
        nil, "", "  ", "$(JOIN_LINK_HOST)", "https://example.com", "example.com/path", "example.com:8080",
    ])
    func invalidHost(host: String?) {
        #expect(JoinLink(host: host) == nil)
    }

    @Test("Reads the host from the Info.plist")
    func infoPlist() {
        #expect(JoinLink(infoDictionary: ["JoinLinkHost": "Example.com"])?.host == "example.com")
        #expect(JoinLink(infoDictionary: [:]) == nil)
    }
}

@MainActor
@Suite("Invite links", .timeLimit(.minutes(1)))
struct InviteLinkTests {
    private let connection = FakeServerConnection()
    private let link = JoinLink(host: "chain-of-command-g8pw.onrender.com")!

    func makeSession(joinLink: JoinLink? = JoinLink(host: "chain-of-command-g8pw.onrender.com")) -> GameSession {
        GameSession(
            makeConnection: { [connection] in connection },
            serverURL: { URL(string: "ws://localhost:8080/ws")! },
            joinLink: joinLink)
    }

    func freshDefaults(name: String? = nil) -> UserDefaults {
        let suite = "InviteLinkTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        if let name { defaults.set(name, forKey: TitleViewModel.lastUsernameKey) }
        return defaults
    }

    @Test("On the title screen with a saved name, a link joins the room straight away",
          arguments: ["https://chain-of-command-g8pw.onrender.com/join/KXQT", "chainofcommand://join/KXQT"])
    func joinsImmediately(raw: String) async {
        let session = makeSession()
        let vm = TitleViewModel(session: session, defaults: freshDefaults(name: "Bob"))
        #expect(session.handleOpenURL(URL(string: raw)!))
        await vm.consumeInvite()
        #expect(session.pendingInviteCode == nil)
        #expect(connection.sentMessages == [.joinRoom(.init(roomCode: "KXQT", username: "Bob"))])
        // The sheet shows the progress, and any error inline.
        #expect(vm.isJoinSheetPresented)
        #expect(vm.joinCode == "KXQT")
        #expect(vm.isJoining)
    }

    @Test("Without a name yet, the code waits with a hint; Join Game then joins it directly")
    func waitsForName() async {
        let session = makeSession()
        let vm = TitleViewModel(session: session, defaults: freshDefaults())
        session.handleOpenURL(link.url(for: "KXQT"))
        await vm.consumeInvite()
        #expect(!vm.isJoinSheetPresented)
        #expect(connection.sentMessages.isEmpty)
        #expect(vm.inviteHint == "Enter your name, then tap Join Game to join KXQT.")

        vm.username = "Bob"
        await vm.joinGameTapped()
        #expect(connection.sentMessages == [.joinRoom(.init(roomCode: "KXQT", username: "Bob"))])
        #expect(vm.inviteHint == nil)
    }

    @Test("Without an invite, Join Game just opens an empty sheet")
    func joinGameWithoutInvite() async {
        let vm = TitleViewModel(session: makeSession(), defaults: freshDefaults(name: "Bob"))
        await vm.joinGameTapped()
        #expect(vm.isJoinSheetPresented)
        #expect(vm.joinCode == "")
        #expect(connection.sentMessages.isEmpty)
    }

    @Test("Already in a room: the same room's link does nothing; another room's asks to leave first")
    func inRoom() async {
        let session = makeSession()
        await session.join(code: "KXQT", username: "Bob")
        session.handle(TestRooms.joined(TestRooms.room(), as: "b"))

        #expect(session.handleOpenURL(link.url(for: "KXQT")))
        #expect(session.lastError == nil)
        #expect(session.pendingInviteCode == nil)

        session.handleOpenURL(link.url(for: "MBRZ"))
        #expect(session.lastError?.message == "You're already in room KXQT. Leave it first to join MBRZ.")
        #expect(session.pendingInviteCode == nil)
    }

    @Test("Other URLs, or links turned off, are ignored")
    func ignored() {
        let session = makeSession()
        #expect(!session.handleOpenURL(URL(string: "https://example.com/join/KXQT")!))
        #expect(!makeSession(joinLink: nil).handleOpenURL(link.url(for: "KXQT")))
        #expect(session.pendingInviteCode == nil)
    }

    @Test("The lobby's Share message includes the invite link when links are on")
    func shareMessage() async {
        let session = makeSession()
        await session.host(username: "Alice")
        session.handle(TestRooms.joined(TestRooms.room(), as: "h"))
        #expect(LobbyViewModel(session: session).shareMessage
                == "Join my Chain of Command game: KXQT\nhttps://chain-of-command-g8pw.onrender.com/join/KXQT")

        let noLinks = makeSession(joinLink: nil)
        await noLinks.host(username: "Alice")
        noLinks.handle(TestRooms.joined(TestRooms.room(), as: "h"))
        #expect(LobbyViewModel(session: noLinks).shareMessage == "Join my Chain of Command game: KXQT")
    }
}
