import Foundation

/// Picks the ranging backend for this run. The app's `make(localPlayerID:)`
/// (iOS-only, it needs NearbyInteraction) builds the chosen service.
public enum RangingServiceFactory {
    public enum Backend: Equatable, Sendable {
        case simulated
        case nearbyInteraction
    }

    /// Simulated in the iOS Simulator (no UWB) or when the Debug toggle
    /// "Use simulated ranging" is on; NearbyInteraction otherwise. Like the
    /// server URL override, the toggle is ignored in Release builds.
    public static func backend(defaults: UserDefaults = .standard, isSimulator: Bool, isDebugBuild: Bool) -> Backend {
        if isSimulator { return .simulated }
        if isDebugBuild, defaults.bool(forKey: AppConfig.useSimulatedRangingKey) { return .simulated }
        return .nearbyInteraction
    }
}
