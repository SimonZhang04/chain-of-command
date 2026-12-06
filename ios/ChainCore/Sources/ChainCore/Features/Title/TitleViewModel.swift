import Foundation
import Observation

/// State and actions for the Title screen and its Join sheet (#13). The views
/// only bind to this and call its methods.
@MainActor
@Observable
public final class TitleViewModel {
    /// UserDefaults key for the last valid username, prefilled on launch.
    public static let lastUsernameKey = "title.lastUsername"

    public var username: String

    /// The room code as typed, normalized on every change (upper-cased,
    /// alphabet only, at most 4 characters).
    public var joinCode: String = "" {
        didSet {
            let normalized = RoomCodeRules.normalize(joinCode)
            if normalized != joinCode { joinCode = normalized }
        }
    }

    /// Whether the Join sheet is open. While it is, join errors show inline
    /// in the sheet instead of as the root alert.
    public var isJoinSheetPresented = false {
        didSet {
            if isJoinSheetPresented {
                session.inlineErrorRequests.insert(.joinRoom)
            } else {
                session.inlineErrorRequests.remove(.joinRoom)
                if session.lastError?.request == .joinRoom { session.lastError = nil }
            }
        }
    }

    @ObservationIgnored private let session: GameSession
    @ObservationIgnored private let defaults: UserDefaults

    public init(session: GameSession, defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
        username = defaults.string(forKey: Self.lastUsernameKey) ?? ""
    }

    // MARK: Derived state

    /// The inline validation message under the username field, if any.
    public var usernameMessage: String? { UsernameRules.problem(with: username)?.message }

    public var isHosting: Bool { session.pendingRequest == .createRoom }
    /// A room code from an invite link, waiting for the player to enter a
    /// name (the Join sheet opens with it once they tap Join Game).
    public private(set) var invitedCode: String?

    /// Shown under the name field while an invite waits for a name.
    public var inviteHint: String? {
        guard let invitedCode, !isJoinSheetPresented else { return nil }
        return "Enter your name, then tap Join Game to join \(invitedCode)."
    }

    /// The recent room being rejoined, while that request is in flight.
    public private(set) var rejoiningCode: String?
    public var isJoining: Bool { session.pendingRequest == .joinRoom }
    public var isBusy: Bool { session.pendingRequest != nil }

    /// Host Game and Join Game are enabled only for a valid name and when idle.
    public var canStart: Bool { UsernameRules.isValid(username) && !isBusy }

    /// Join (in the sheet) needs a complete code as well.
    public var canSubmitJoin: Bool { canStart && RoomCodeRules.isComplete(joinCode) }

    /// A server error for the join request, shown in the sheet.
    public var joinErrorMessage: String? {
        guard let error = session.lastError, error.request == .joinRoom else { return nil }
        return error.message
    }

    // MARK: Recent rooms

    /// Rooms this phone was in recently (newest first), for Rejoin.
    public var recentRooms: [RecentRoom] { session.recentRooms?.visibleRooms ?? [] }

    public func isRejoining(_ room: RecentRoom) -> Bool {
        session.pendingRequest == .rejoinRoom && rejoiningCode == room.code
    }

    /// Rejoin uses the name saved with that room, so it doesn't need a valid
    /// name in the field.
    public var canRejoin: Bool { !isBusy }

    public func rejoin(_ room: RecentRoom) async {
        guard canRejoin else { return }
        // Kept after the call returns: the answer arrives later, and
        // isRejoining also checks the request is still pending.
        rejoiningCode = room.code
        await session.rejoin(room)
    }

    public func forget(_ room: RecentRoom) {
        session.recentRooms?.remove(code: room.code)
    }

    // MARK: Actions

    public func host() async {
        guard canStart else { return }
        let name = rememberName()
        await session.host(username: name)
    }

    /// Picks up an invite link's code from the session and joins that room
    /// straight away, with the saved name. Without a valid name it waits:
    /// the player enters one and taps Join Game.
    public func consumeInvite() async {
        guard let code = session.pendingInviteCode else { return }
        session.pendingInviteCode = nil
        invitedCode = code
        if canStart { await joinGameTapped() }
    }

    /// The Join Game button. With an invite waiting it joins that room
    /// directly (the sheet opens to show progress and any error, like "No
    /// room with that code"); otherwise it opens the sheet to type a code.
    public func joinGameTapped() async {
        let hadInvite = invitedCode != nil
        openJoinSheet()
        if hadInvite, isJoinSheetPresented { await join() }
    }

    public func openJoinSheet() {
        guard canStart else { return }
        joinCode = invitedCode ?? ""
        invitedCode = nil
        session.lastError = nil
        isJoinSheetPresented = true
    }

    public func join() async {
        guard canSubmitJoin else { return }
        let name = rememberName()
        session.lastError = nil
        await session.join(code: joinCode, username: name)
    }

    /// Clears a shown join error as soon as the player edits the code again.
    public func joinCodeEdited() {
        if session.lastError?.request == .joinRoom { session.lastError = nil }
    }

    /// Trims, persists and returns the current (valid) name.
    private func rememberName() -> String {
        let name = UsernameRules.trimmed(username)
        username = name
        defaults.set(name, forKey: Self.lastUsernameKey)
        return name
    }
}
