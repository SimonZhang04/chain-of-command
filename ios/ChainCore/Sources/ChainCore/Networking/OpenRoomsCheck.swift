import Foundation

/// Asks the server which recent rooms can still be entered (`POST /rooms/open`,
/// PROTOCOL.md §12): a room is open if this phone's saved session still holds
/// a seat in it, or if it's in its lobby and not full. The server only answers
/// about codes sent, so this can't discover other rooms.
public enum OpenRoomsCheck {
    struct Request: Encodable {
        struct Room: Encodable {
            let code: String
            let sessionToken: String?
        }
        let rooms: [Room]
    }

    struct Response: Decodable {
        let open: [String]
    }

    public static func url(for serverURL: URL) -> URL? {
        ServerWakeUp.httpURL(for: serverURL, path: "/rooms/open")
    }

    /// The codes of `rooms` that are open. Throws if the server can't be
    /// reached or answers with anything but 200.
    public static func openCodes(
        of rooms: [RecentRoom], serverURL: URL, session: URLSession = .shared
    ) async throws -> Set<String> {
        guard let url = url(for: serverURL) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            Request(rooms: rooms.map { .init(code: $0.code, sessionToken: $0.sessionToken) }))
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return Set(try JSONDecoder().decode(Response.self, from: data).open)
    }
}
