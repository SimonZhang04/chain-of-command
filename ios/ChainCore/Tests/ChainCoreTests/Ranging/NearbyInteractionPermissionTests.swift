import Foundation
import Testing
@testable import ChainCore

@MainActor
struct NearbyInteractionPermissionTests {
    @Test func requestRunsASessionAgainstItsOwnToken() {
        let factory = FakeSessionFactory()
        let permission = NearbyInteractionPermission(isAvailable: true, makeSession: factory.make)

        permission.request()

        #expect(factory.sessions.count == 1)
        let session = factory.sessions[0]
        #expect(session.runTokens == [session.discoveryTokenData!])
        #expect(permission.status == .requested)
        #expect(permission.isHoldingSession)
    }

    @Test func doesNothingWhenUnavailable() {
        let factory = FakeSessionFactory()
        let permission = NearbyInteractionPermission(isAvailable: false, makeSession: factory.make)

        permission.request()

        #expect(factory.sessions.isEmpty)
        #expect(permission.status == .notRequested)
    }

    @Test func repeatedRequestsReuseTheHeldSession() {
        let factory = FakeSessionFactory()
        let permission = NearbyInteractionPermission(isAvailable: true, makeSession: factory.make)

        permission.request()
        permission.request()

        #expect(factory.sessions.count == 1)
    }

    @Test func denialIsReportedAndTheSessionReleased() {
        let factory = FakeSessionFactory()
        let permission = NearbyInteractionPermission(isAvailable: true, makeSession: factory.make)

        permission.request()
        factory.sessions[0].emit(.invalidated(.userDidNotAllow))

        #expect(permission.status == .denied)
        #expect(factory.sessions[0].isInvalidated)
        #expect(!permission.isHoldingSession)
    }

    @Test func otherInvalidationsAreNotTreatedAsDenial() {
        let factory = FakeSessionFactory()
        let permission = NearbyInteractionPermission(isAvailable: true, makeSession: factory.make)

        permission.request()
        factory.sessions[0].emit(.invalidated(.other("boom")))

        #expect(permission.status == .requested)
        #expect(!permission.isHoldingSession)
    }

    @Test func distanceEventsAreIgnored() {
        let factory = FakeSessionFactory()
        let permission = NearbyInteractionPermission(isAvailable: true, makeSession: factory.make)

        permission.request()
        factory.sessions[0].emit(.distance(1))
        factory.sessions[0].emit(.suspended)

        #expect(permission.status == .requested)
        #expect(permission.isHoldingSession)
    }

    @Test func requestingAgainAfterDenialPicksUpAGrantFromSettings() {
        let factory = FakeSessionFactory()
        let permission = NearbyInteractionPermission(isAvailable: true, makeSession: factory.make)
        permission.request()
        factory.sessions[0].emit(.invalidated(.userDidNotAllow))

        // Back from Settings with permission granted: no denial arrives.
        permission.request()

        #expect(factory.sessions.count == 2)
        #expect(permission.status == .requested)
    }

    @Test func requestingAgainWhileStillDeniedReportsDenialAgain() {
        let factory = FakeSessionFactory()
        let permission = NearbyInteractionPermission(isAvailable: true, makeSession: factory.make)
        permission.request()
        factory.sessions[0].emit(.invalidated(.userDidNotAllow))

        permission.request()
        factory.sessions[1].emit(.invalidated(.userDidNotAllow))

        #expect(permission.status == .denied)
    }

    @Test func releaseInvalidatesTheSessionAndKeepsStatus() {
        let factory = FakeSessionFactory()
        let permission = NearbyInteractionPermission(isAvailable: true, makeSession: factory.make)
        permission.request()

        permission.release()

        #expect(factory.sessions[0].isInvalidated)
        #expect(factory.sessions[0].eventHandler == nil)
        #expect(!permission.isHoldingSession)
        #expect(permission.status == .requested)
    }

    @Test func missingTokenLeavesNothingRunning() {
        let factory = FakeSessionFactory()
        factory.withoutTokens = true
        let permission = NearbyInteractionPermission(isAvailable: true, makeSession: factory.make)

        permission.request()

        #expect(factory.sessions[0].isInvalidated)
        #expect(!permission.isHoldingSession)
        #expect(permission.status == .notRequested)
    }

    @Test func runFailureReleasesTheSession() {
        let session = FakeNISession(index: 0)
        session.runError = RangingError.sessionFailed("nope")
        let permission = NearbyInteractionPermission(isAvailable: true, makeSession: { session })

        permission.request()

        #expect(session.isInvalidated)
        #expect(!permission.isHoldingSession)
        #expect(permission.status == .notRequested)
    }
}
