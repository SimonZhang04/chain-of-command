import Foundation
import Observation

/// Asks for Nearby Interaction permission ahead of seat detection.
///
/// NearbyInteraction has no authorization API: iOS shows its prompt the first
/// time a session runs, and a denial only surfaces as the session being
/// invalidated with `userDidNotAllow`. Left alone, that first run happens
/// inside a detection attempt's short measurement window, so the prompt pops
/// up mid-attempt, the sessions are torn down when the window ends, and the
/// phone reports no data.
///
/// ``request()`` runs a throwaway session pointed at its own discovery token.
/// It measures nothing, but running it is enough for iOS to show the prompt
/// now (first launch), or to report a denial made earlier. The lobby holds
/// it while the player waits, and ``release()``s it on leaving, so it is gone
/// before detection opens its own sessions.
@MainActor
@Observable
public final class NearbyInteractionPermission {
    public enum Status: Equatable, Sendable {
        /// Not asked yet, or this device can't use NearbyInteraction.
        case notRequested
        /// The prompt was triggered (or permission was already granted).
        /// There is no callback for "allowed", so this is as far as it gets.
        case requested
        /// The user denied Nearby Interaction for this app.
        case denied
    }

    public private(set) var status: Status = .notRequested

    @ObservationIgnored private let isAvailable: Bool
    @ObservationIgnored private let makeSession: @MainActor () -> any NISessionProtocol
    @ObservationIgnored private var session: (any NISessionProtocol)?

    /// `isAvailable` is false when ranging is simulated or the device has no
    /// UWB; then ``request()`` does nothing.
    public init(isAvailable: Bool, makeSession: @escaping @MainActor () -> any NISessionProtocol) {
        self.isAvailable = isAvailable
        self.makeSession = makeSession
    }

    /// Triggers the permission prompt, or rediscovers a denial. Safe to call
    /// repeatedly: it does nothing while a request is outstanding. Call it
    /// again after returning from Settings to pick up a change.
    public func request() {
        guard isAvailable, session == nil else { return }
        let session = makeSession()
        session.eventHandler = { [weak self] event in
            self?.handle(event)
        }
        guard let token = session.discoveryTokenData else {
            session.eventHandler = nil
            session.invalidate()
            return
        }
        self.session = session
        do {
            try session.run(peerTokenData: token)
            // A denial made earlier arrives right after `run`; if none does,
            // the user allowed it (possibly just now, in Settings).
            status = .requested
        } catch {
            release()
        }
    }

    /// Ends the throwaway session. Keeps ``status``.
    public func release() {
        guard let session else { return }
        session.eventHandler = nil
        session.invalidate()
        self.session = nil
    }

    private func handle(_ event: NISessionEvent) {
        guard case .invalidated(let failure) = event else { return }
        status = failure == .userDidNotAllow ? .denied : .requested
        release()
    }

    /// Whether a throwaway session is currently held. For tests.
    var isHoldingSession: Bool { session != nil }
}
