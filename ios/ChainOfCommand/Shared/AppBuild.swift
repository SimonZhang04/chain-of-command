import ChainCore
import Foundation

/// Facts about this app binary, compiled into the app target itself.
enum AppBuild {
    /// Whether the app was compiled with the `DEBUG` flag. Decided here, in the
    /// app target, and passed into ChainCore wherever Debug-only behaviour applies.
    static let isDebug: Bool = {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }()

    /// The server URL the app should connect to (see `AppConfig.resolveServerURL`).
    static var serverURL: URL {
        AppConfig.resolveServerURL(isDebugBuild: isDebug).url
    }
}
