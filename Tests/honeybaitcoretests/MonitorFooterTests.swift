import XCTest
@testable import honeybaitcore

final class MonitorFooterTests: XCTestCase {
    private func footer(initial: Bool = false, configured: Bool = true,
                        transition: Bool = false, retrying: Bool = false,
                        paused: Bool = false, live: Bool = true,
                        pausedVerified: Bool = false,
                        canPause: Bool = true, canResume: Bool = false) -> MonitorFooterPresentation {
        MonitorFooterPresentation(initialCheck: initial, configured: configured,
            transitioning: transition, retrying: retrying, displayedPaused: paused,
            verified: live, pausedVerified: pausedVerified, canPause: canPause, canResume: canResume)
    }
    func testPauseArtworkStaysStableAcrossIntermediateReplies() {
        // Given
        let active = footer()
        for live in [false, true] {
            for pausedVerified in [false, true] {
                // When
                let pending = footer(transition: true, live: live, pausedVerified: pausedVerified, canPause: false)
                // Then
                XCTAssertEqual(pending.status, active.status)
                XCTAssertEqual(pending.action, active.action)
                XCTAssertEqual(pending.enabled, active.enabled)
                XCTAssertTrue(pending.busy)
            }
        }
    }
    func testResumeArtworkStaysStableAcrossIntermediateReplies() {
        // Given
        let paused = footer(paused: true, live: false, pausedVerified: true, canPause: false, canResume: true)
        for live in [false, true] {
            for pausedVerified in [false, true] {
                // When
                let pending = footer(transition: true, paused: true, live: live,
                                     pausedVerified: pausedVerified, canPause: false)
                // Then
                XCTAssertEqual(pending.status, paused.status)
                XCTAssertEqual(pending.action, paused.action)
                XCTAssertEqual(pending.enabled, paused.enabled)
            }
        }
        // When
        let active = footer()
        // Then
        XCTAssertEqual(active.status, .monitoring)
        XCTAssertEqual(active.action, .pause)
    }
    func testActualSetupFailureOverridesTransition() {
        // Given
        let configured = false, live = false
        // When
        let failed = footer(configured: configured, transition: true, live: live, canPause: false)
        let recovered = footer(configured: configured, live: live, canPause: false)
        // Then
        XCTAssertEqual(failed.status, .setup)
        XCTAssertEqual(failed.action, .setup)
        XCTAssertFalse(failed.enabled)
        XCTAssertFalse(recovered.enabled)
        XCTAssertEqual(recovered.action, .setup)
    }
    func testInitialAndUnverifiedStatesAreNotShownAsActive() {
        // Given
        let initialCheck = true, live = false
        // When
        let initial = footer(initial: initialCheck)
        let unverified = footer(live: live, canPause: false)
        // Then
        XCTAssertEqual(initial.status, .checking)
        XCTAssertFalse(initial.enabled)
        XCTAssertEqual(unverified.status, .checking)
        XCTAssertFalse(unverified.enabled)
    }

    func testBackgroundRecheckKeepsTheLastStateOnScreen() {
        // Given
        let quietRecheck = true
        // When
        let recheck = MonitorFooterPresentation(initialCheck: false, configured: true, transitioning: false,
            retrying: false, displayedPaused: false, verified: false, pausedVerified: false,
            canPause: false, canResume: false, quietRecheck: quietRecheck)
        let pausedRecheck = MonitorFooterPresentation(initialCheck: false, configured: true, transitioning: false,
            retrying: false, displayedPaused: true, verified: false, pausedVerified: false,
            canPause: false, canResume: false, quietRecheck: quietRecheck)
        let launch = MonitorFooterPresentation(initialCheck: true, configured: true, transitioning: false,
            retrying: false, displayedPaused: false, verified: false, pausedVerified: false,
            canPause: false, canResume: false, quietRecheck: quietRecheck)
        let setup = MonitorFooterPresentation(initialCheck: false, configured: false, transitioning: false,
            retrying: false, displayedPaused: false, verified: false, pausedVerified: false,
            canPause: false, canResume: false, quietRecheck: quietRecheck)
        // Then
        XCTAssertEqual(recheck.status, footer().status)
        XCTAssertEqual(recheck.action, footer().action)
        XCTAssertTrue(recheck.enabled)
        XCTAssertFalse(recheck.busy)
        XCTAssertEqual(pausedRecheck.status, .paused)
        XCTAssertEqual(pausedRecheck.action, .resume)
        XCTAssertEqual(launch.status, .checking)
        XCTAssertEqual(setup.status, .setup)
    }

    func testPausingHasNoIntermediateLabelButResumingDoes() {
        // Given
        let pauseTarget: Bool? = true, resumeTarget: Bool? = false
        // When
        let pausingTitle = MonitorFooterPresentation.pendingTitle(pauseTarget: pauseTarget, resumeChecking: false)
        let idleTitle = MonitorFooterPresentation.pendingTitle(pauseTarget: nil, resumeChecking: false)
        let resumingTitle = MonitorFooterPresentation.pendingTitle(pauseTarget: resumeTarget, resumeChecking: false)
        let checkingTitle = MonitorFooterPresentation.pendingTitle(pauseTarget: nil, resumeChecking: true)
        let pausing = MonitorFooterPresentation(initialCheck: false, configured: true, transitioning: true,
                                                retrying: false, displayedPaused: true, verified: false,
                                                pausedVerified: false, canPause: false, canResume: false)
        // Then
        XCTAssertNil(pausingTitle)
        XCTAssertNil(idleTitle)
        XCTAssertEqual(resumingTitle, "Resuming…")
        XCTAssertEqual(checkingTitle, "Resuming…")
        XCTAssertEqual(pausing.status, .paused)
        XCTAssertEqual(pausing.action, .resume)
        XCTAssertTrue(pausing.enabled)
        XCTAssertTrue(pausing.busy)
    }

    func testStatusWordingIsSharedAndSaysActive() {
        // Given
        let active = footer()
        let paused = footer(paused: true, live: false, pausedVerified: true, canPause: false, canResume: true)
        let initial = footer(initial: true), unconfigured = footer(configured: false)
        // When
        let titles = [active, paused, initial, unconfigured].map(\.statusTitle)
        let symbol = active.statusSymbol
        // Then
        XCTAssertEqual(titles, ["Monitoring active", "Monitoring paused", "Checking…", "Setup required"])
        XCTAssertEqual(symbol, "checkmark.circle.fill")
    }
}
