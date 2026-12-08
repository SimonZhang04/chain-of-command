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
                session.inlineErrorRequests.formUnion(Self.joinRequests)
            } else {
                joinSheetAsksForName = false
                session.inlineErrorRequests.subtract(Self.joinRequests)
                if let request = session.lastError?.request, Self.joinRequests.contains(request) {
                    session.lastError = nil
                }
            }
        }
    }

    /// Joining by code is a `.joinRoom`, or a `.rejoinRoom` when this phone
    /// still holds a seat in that room (see `join()`).
    private static let joinRequests: Set<GameSession.RequestKind> = [.joinRoom, .rejoinRoom]

    /// Asks the server which of these recent rooms are open (see
    /// `OpenRoomsCheck`). Returns their codes.
    public typealias CheckOpenRooms = @MainActor ([RecentRoom]) async throws -> Set<String>

    @ObservationIgnored private let session: GameSession
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let checkOpenRooms: CheckOpenRooms?
    /// The open codes from the last check; nil until one has answered.
    private var openCodes: Set<String>?

    /// Without `checkOpenRooms` (previews, tests), every recent room shows.
    public init(session: GameSession, defaults: UserDefaults = .standard, checkOpenRooms: CheckOpenRooms? = nil) {
        self.session = session
        self.defaults = defaults
        self.checkOpenRooms = checkOpenRooms
        username = defaults.string(forKey: Self.lastUsernameKey) ?? ""
    }

    // MARK: Derived state

    /// The inline validation message under the username field, if any.
    public var usernameMessage: String? { UsernameRules.problem(with: username)?.message }

    public var isHosting: Bool { session.pendingRequest == .createRoom }
    /// The Join sheet also asks for a name: it was opened by an invite link
    /// before the player had a valid name.
    public private(set) var joinSheetAsksForName = false

    /// The recent room being rejoined, while that request is in flight.
    public private(set) var rejoiningCode: String?
    public var isJoining: Bool {
        session.pendingRequest == .joinRoom || (session.pendingRequest == .rejoinRoom && rejoiningCode == joinCode)
    }
    public var isBusy: Bool { session.pendingRequest != nil }

    /// Host, join or rejoin is still waiting for the server to answer, e.g.
    /// while it starts up. The view shows "Waking up the server…" once this
    /// has lasted a few seconds.
    public var isWaitingForServer: Bool { session.isWaitingForConnection }

    /// Cancel on the "Waking up the server…" notice.
    public func cancelWaitingForServer() {
        session.cancelPendingRequest()
        rejoiningCode = nil
    }

    /// Host Game and Join Game are enabled only for a valid name and when idle.
    public var canStart: Bool { UsernameRules.isValid(username) && !isBusy }

    /// Join (in the sheet) needs a complete code as well.
    public var canSubmitJoin: Bool { canStart && RoomCodeRules.isComplete(joinCode) }

    /// A server error for the join request, shown in the sheet.
    public var joinErrorMessage: String? {
        guard let error = session.lastError, let request = error.request, Self.joinRequests.contains(request)
        else { return nil }
        return error.message
    }

    // MARK: Recent rooms

    /// Rooms this phone was in recently (newest first) that it can still get
    /// into, for Rejoin. Empty until the server has said which are open: a
    /// room that's gone, started without us, or full isn't listed.
    public var recentRooms: [RecentRoom] {
        let all = session.recentRooms?.visibleRooms ?? []
        guard checkOpenRooms != nil else { return all }
        guard let openCodes else { return [] }
        return all.filter { openCodes.contains($0.code) }
    }

    /// Asks the server which recent rooms are open. If it can't be reached,
    /// every recent room shows (Rejoin then reports any that are gone).
    public func refreshOpenRooms() async {
        guard let checkOpenRooms else { return }
        let all = session.recentRooms?.visibleRooms ?? []
        guard !all.isEmpty else {
            openCodes = []
            return
        }
        do {
            openCodes = try await checkOpenRooms(all)
        } catch {
            if openCodes == nil { openCodes = Set(all.map(\.code)) }
        }
    }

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

    /// Picks up an invite link's code from the session. With a valid name it
    /// joins that room straight away, with no sheet (an error, like "No room
    /// with that code", shows as the usual alert). Without one it opens the
    /// Join sheet with the code filled in and a name field to fill.
    public func consumeInvite() async {
        guard let code = session.pendingInviteCode else { return }
        session.pendingInviteCode = nil
        joinCode = code
        session.lastError = nil
        if UsernameRules.isValid(username) {
            await join()
        } else {
            joinSheetAsksForName = true
            isJoinSheetPresented = true
        }
    }

    /// The Join Game button: opens the sheet to type a code.
    public func openJoinSheet() {
        guard canStart else { return }
        joinCode = ""
        session.lastError = nil
        isJoinSheetPresented = true
    }

    /// Joins the room in `joinCode`. If this phone still has a session key
    /// for that room (the app was closed or reinstalled while in it), it
    /// takes that seat back instead: joining by name would fail, because the
    /// server holds the old seat under the same name for a while.
    public func join() async {
        guard canSubmitJoin else { return }
        let name = rememberName()
        session.lastError = nil
        if let held = recentRooms.first(where: { $0.code == joinCode && $0.sessionToken != nil }) {
            rejoiningCode = held.code
            await session.rejoin(held)
        } else {
            await session.join(code: joinCode, username: name)
        }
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
