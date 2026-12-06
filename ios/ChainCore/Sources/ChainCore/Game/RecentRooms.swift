import Foundation
import Observation

/// A room this phone was in recently, for the title screen's Rejoin list.
public struct RecentRoom: Codable, Equatable, Identifiable, Sendable {
    public var id: String { code }
    public let code: String
    /// The name this phone used there; a fallback `join_room` uses it again.
    public var username: String
    /// The key for `resume_session` (PROTOCOL.md §7.11). `nil` once it's known
    /// to be useless (the player left, or the server said it's gone): Rejoin
    /// then joins by code as a new player, which only works in the lobby.
    public var sessionToken: String?
    public var lastJoined: Date

    public init(code: String, username: String, sessionToken: String?, lastJoined: Date) {
        self.code = code
        self.username = username
        self.sessionToken = sessionToken
        self.lastJoined = lastJoined
    }
}

/// The rooms this phone joined recently, newest first, saved across launches
/// so a player whose app was closed mid-game can get their seat back.
///
/// Rooms live only in the server's memory, so entries go stale: they drop off
/// after `maxAge`, and when the server says the room is gone.
@MainActor
@Observable
public final class RecentRoomsStore {
    public static let defaultsKey = "recentRooms"
    public static let maxCount = 5
    /// Rooms are in-memory on the server and rarely last this long.
    public static let maxAge: TimeInterval = 24 * 60 * 60

    public private(set) var rooms: [RecentRoom]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date

    public init(defaults: UserDefaults, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        let saved = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([RecentRoom].self, from: $0) } ?? []
        rooms = saved
        pruneAndSave()
    }

    /// The rooms to show: fresh ones only, newest first.
    public var visibleRooms: [RecentRoom] {
        let cutoff = now().addingTimeInterval(-Self.maxAge)
        return rooms.filter { $0.lastJoined >= cutoff }
    }

    /// Records a create, join or resume (moves the room to the top).
    public func record(code: String, username: String, sessionToken: String?) {
        rooms.removeAll { $0.code == code }
        rooms.insert(RecentRoom(code: code, username: username, sessionToken: sessionToken, lastJoined: now()), at: 0)
        pruneAndSave()
    }

    /// Keeps the room but forgets its session key (it can't be resumed).
    public func forgetSession(code: String) {
        guard let index = rooms.firstIndex(where: { $0.code == code }) else { return }
        rooms[index].sessionToken = nil
        pruneAndSave()
    }

    public func remove(code: String) {
        rooms.removeAll { $0.code == code }
        pruneAndSave()
    }

    private func pruneAndSave() {
        let cutoff = now().addingTimeInterval(-Self.maxAge)
        rooms = Array(rooms.filter { $0.lastJoined >= cutoff }.prefix(Self.maxCount))
        defaults.set(try? JSONEncoder().encode(rooms), forKey: Self.defaultsKey)
    }
}
