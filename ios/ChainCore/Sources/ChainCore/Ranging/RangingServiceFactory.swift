import Foundation

/// Picks the ranging backend for this run. The app's `make(localPlayerID:)`
/// (iOS-only, it needs NearbyInteraction) builds the chosen service.
public enum RangingServiceFactory {
    public enum Backend: Equatable, Sendable {
        case simulated
        case nearbyInteraction
    }

    /// Simulated in the iOS Simulator (no UWB) or when the debug toggle
    /// "Use simulated ranging" is on; NearbyInteraction otherwise. The toggle
    /// only counts where debug tools are (Debug and TestFlight builds), not in
    /// an App Store build.
    public static func backend(defaults: UserDefaults = .standard, isSimulator: Bool, debugToolsEnabled: Bool) -> Backend {
        if isSimulator { return .simulated }
        if debugToolsEnabled, defaults.bool(forKey: AppConfig.useSimulatedRangingKey) { return .simulated }
        return .nearbyInteraction
    }
}
