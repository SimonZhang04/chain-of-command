import Foundation

/// Wakes the game server before it's needed. Render's free tier stops a server
/// after 15 minutes idle and takes 30-60 s to start it again on the next
/// request, so the title screen calls ``ping(serverURL:)`` when it appears:
/// by the time the player has typed a name and tapped Host, it's usually up.
public enum ServerWakeUp {
    /// The server's `GET /healthz` for its WebSocket URL: `wss://host/ws`
    /// becomes `https://host/healthz` (and `ws` becomes `http`).
    public static func healthURL(for serverURL: URL) -> URL? {
        httpURL(for: serverURL, path: "/healthz")
    }

    /// An HTTP endpoint on the same server as the WebSocket URL.
    static func httpURL(for serverURL: URL, path: String) -> URL? {
        guard var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) else { return nil }
        switch components.scheme?.lowercased() {
        case "wss": components.scheme = "https"
        case "ws": components.scheme = "http"
        default: return nil
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// Sends one health check and ignores the answer. Waits up to 90 s, which
    /// covers a cold start; errors (no network, server down) are dropped.
    public static func ping(serverURL: URL, session: URLSession = .shared) async {
        guard let url = healthURL(for: serverURL) else { return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90)
        request.httpMethod = "GET"
        _ = try? await session.data(for: request)
    }
}
