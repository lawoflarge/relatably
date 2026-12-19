import XCTest
@testable import Relatably

// Task 11 — AdManager pure-logic tests (docs/superpowers/plans/rn-extraction/
// core-libs.md §4). NO GoogleMobileAds network/init here: everything goes
// through injected UserDefaults, an injected loader closure and the
// InMemory-backed InterstitialGate.

// MARK: - Fakes

/// Loaded-interstitial fake — records show() and reports back into the
/// shared event log so tests can assert exact load→reserve→show ordering.
private final class FakeInterstitial: InterstitialController, @unchecked Sendable {
    let onShow: () -> Void
    let dismissed: Bool
    init(dismissed: Bool = true, onShow: @escaping () -> Void = {}) {
        self.dismissed = dismissed
        self.onShow = onShow
    }
    @MainActor func show(when allowed: @MainActor () -> Bool) async -> Bool {
        guard allowed() else { return false }
        onShow()
        return dismissed
    }
}

/// Lets the gate-order test observe when the reservation was written.
private final class RecordingStringStore: StringStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    let onSet: (String) -> Void
    init(onSet: @escaping (String) -> Void = { _ in }) { self.onSet = onSet }
    func get(_ key: String) throws -> String? { values[key] }
    func set(_ key: String, _ value: String) throws {
        values[key] = value
        onSet(key)
    }
}

// MARK: - Tests

final class AdManagerTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "AdManagerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: Unit-ID resolution (§4.4)

    func testDebugDefaultsToGoogleTestInterstitialUnit() {
        XCTAssertEqual(
            AdManager.interstitialUnitId(isDebugBuild: true, defaults: defaults),
            "ca-app-pub-3940256099942544/4411468910"
        )
    }

    func testReleaseDefaultsToProductionInterstitialUnit() {
        XCTAssertEqual(
            AdManager.interstitialUnitId(isDebugBuild: false, defaults: defaults),
            "ca-app-pub-6563643868702361/2000809540"
        )
    }

    /// `-admobInterstitialId <unit>` launch arg (native replacement for
    /// EXPO_PUBLIC_ADMOB_INTERSTITIAL_ID) is a Debug-only lever. Release ignores it:
    /// UserDefaults.standard is writable from outside the app, and a foreign unit id
    /// puts invalid traffic on the publisher account.
    func testOverrideKeyWinsInDebugOnly() {
        defaults.set("custom-unit-id", forKey: AdManager.unitIdOverrideKey)
        XCTAssertEqual(AdManager.interstitialUnitId(isDebugBuild: true, defaults: defaults), "custom-unit-id")
        XCTAssertEqual(
            AdManager.interstitialUnitId(isDebugBuild: false, defaults: defaults),
            "ca-app-pub-6563643868702361/2000809540"
        )
    }

    // MARK: Enable gate (§4.3 — Release always on, Debug opt-in)

    func testAdsEnabledMatrix() {
        // Release: always enabled, flag irrelevant.
        XCTAssertTrue(AdManager.isAdsEnabled(isDebugBuild: false, defaults: defaults))
        defaults.set("NO", forKey: AdManager.adsEnabledKey)
        XCTAssertTrue(AdManager.isAdsEnabled(isDebugBuild: false, defaults: defaults))

        // Debug: off by default, on only with the launch-arg flag.
        defaults.removeObject(forKey: AdManager.adsEnabledKey)
        XCTAssertFalse(AdManager.isAdsEnabled(isDebugBuild: true, defaults: defaults))
        // Launch arg `-adsEnabled YES` lands in UserDefaults as the string
        // "YES" (NSArgumentDomain) — simulate exactly that.
        defaults.set("YES", forKey: AdManager.adsEnabledKey)
        XCTAssertTrue(AdManager.isAdsEnabled(isDebugBuild: true, defaults: defaults))
        defaults.set("NO", forKey: AdManager.adsEnabledKey)
        XCTAssertFalse(AdManager.isAdsEnabled(isDebugBuild: true, defaults: defaults))
    }

    // MARK: loadInterstitialOnce (§4.6)

    func testLoadReturnsNilWithoutCallingLoaderWhenAdsDisabled() async {
        // Debug, no flag → disabled → nil and the loader must never run.
        let result = await AdManager.loadInterstitialOnce(
            isDebugBuild: true,
            defaults: defaults,
            loader: { _ in
                XCTFail("loader must not be called when ads are disabled")
                return nil
            }
        )
        XCTAssertNil(result)
    }

    func testLoadPassesResolvedUnitIdAndReturnsController() async {
        let received = expectation(description: "loader called")
        let result = await AdManager.loadInterstitialOnce(
            isDebugBuild: false, // release → enabled, prod unit
            defaults: defaults,
            loader: { unitId in
                XCTAssertEqual(unitId, AdManager.prodInterstitialUnitId)
                received.fulfill()
                return FakeInterstitial()
            }
        )
        XCTAssertNotNil(result)
        await fulfillment(of: [received], timeout: 1)
    }

    /// First-event-wins timeout: a loader that never settles must resolve nil
    /// after the (injected, short) timeout — never hang the post-reveal flow.
    func testLoadTimesOutToNilWhenLoaderNeverSettles() async {
        let start = Date()
        let result = await AdManager.loadInterstitialOnce(
            isDebugBuild: false,
            defaults: defaults,
            timeoutMs: 50,
            loader: { _ in
                // "Never" settles within the test window.
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                return FakeInterstitial()
            }
        )
        XCTAssertNil(result)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "timeout must win, not the 30 s loader")
    }

    /// Regression: the timeout must bound the RETURN time even when the
    /// loader IGNORES task cancellation — exactly what the production GAD
    /// path does (it parks on a withCheckedContinuation around
    /// InterstitialAd.load, which never observes cancellation). The old
    /// task-group race awaited that parked child at scope exit, deferring
    /// the return until GAD eventually called back.
    func testLoadTimesOutToNilWhenLoaderIgnoresCancellation() async {
        /// Cancellation-ignoring park: hands the continuation out so the
        /// test can resume it AFTER the assertion (leak-safe teardown).
        final class ManualGate: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<Void, Never>?
            private var released = false
            func park() async {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    lock.lock()
                    if released { lock.unlock(); cont.resume(); return }
                    continuation = cont
                    lock.unlock()
                }
            }
            func release() {
                lock.lock()
                released = true
                let cont = continuation
                continuation = nil
                lock.unlock()
                cont?.resume()
            }
        }
        let gate = ManualGate()
        let start = Date()
        let result = await AdManager.loadInterstitialOnce(
            isDebugBuild: false,
            defaults: defaults,
            timeoutMs: 100,
            loader: { _ in
                await gate.park() // ignores cancellation, like GAD's callback
                return FakeInterstitial()
            }
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertNil(result)
        XCTAssertLessThan(elapsed, 2, "100 ms timeout must bound the return even when the loader ignores cancellation")
        gate.release() // parked loader finishes now; its late result is dropped
    }

    func testProductionLoadTimeoutIs8000Milliseconds() {
        XCTAssertEqual(AdManager.loadTimeoutMs, 8000)
    }

    // MARK: Once-per-question gate helper (RN index.tsx handleRevealComplete)

    func testGateHelperSkipsLoadWhenAlreadyShown() async {
        let store = RecordingStringStore()
        try? store.set(InterstitialGate.prefix + "q-1", "1")
        let gate = InterstitialGate(store: store)

        let attempted = await AdManager.showPostRevealInterstitialIfNeeded(
            questionId: "q-1",
            gate: gate,
            eligibility: { 0 },
            load: {
                XCTFail("already-shown question must not trigger a load")
                return nil
            }
        )
        XCTAssertFalse(attempted)
    }

    func testGateHelperLoadsReservesThenShowsInOrder() async {
        final class EventLog: @unchecked Sendable { var events: [String] = [] }
        let log = EventLog()
        let store = RecordingStringStore(onSet: { key in
            XCTAssertEqual(key, InterstitialGate.prefix + "q-2")
            log.events.append("reserve")
        })
        let gate = InterstitialGate(store: store)

        let attempted = await AdManager.showPostRevealInterstitialIfNeeded(
            questionId: "q-2",
            gate: gate,
            eligibility: { 0 },
            load: {
                log.events.append("load")
                return FakeInterstitial(onShow: { log.events.append("show") })
            }
        )

        XCTAssertTrue(attempted)
        XCTAssertEqual(log.events, ["load", "reserve", "show"])
        XCTAssertFalse(gate.canShowInterstitialFor("q-2"))
    }

    @MainActor
    func testLockedStoreSkipsLoadAndKeepsPreviouslyShownAdBlockedAfterUnlock() async {
        let store = RecoverableTokenStore()
        store.stored = "1"
        store.locked = true
        let gate = InterstitialGate(store: store)
        let shown = await AdManager.showPostRevealInterstitialIfNeeded(
            questionId: "locked",
            gate: gate,
            eligibility: { 0 },
            load: { XCTFail("Loaded without reading the ad limit"); return nil }
        )
        XCTAssertFalse(shown)
        XCTAssertEqual(store.writes, 0)
        store.locked = false
        XCTAssertFalse(gate.canShowInterstitialFor("locked"))
    }

    @MainActor
    func testAdRequiresReadableDurableReservationAfterLoad() async {
        enum Failure: CaseIterable { case lockedDuringLoad, rejectedWrite, droppedWrite }
        for failure in Failure.allCases {
            let store = RecoverableTokenStore()
            let gate = InterstitialGate(store: store)
            let shown = await AdManager.showPostRevealInterstitialIfNeeded(
                questionId: "retry",
                gate: gate,
                eligibility: { 0 },
                load: {
                    switch failure {
                    case .lockedDuringLoad: store.locked = true
                    case .rejectedWrite: store.writeFails = true
                    case .droppedWrite: store.dropsWrites = true
                    }
                    return FakeInterstitial { XCTFail("Presented without a durable reservation") }
                }
            )
            XCTAssertFalse(shown)
            XCTAssertEqual(store.writes, failure == .lockedDuringLoad ? 0 : 1)
            store.locked = false
            store.writeFails = false
            store.dropsWrites = false
            let retried = await AdManager.showPostRevealInterstitialIfNeeded(
                questionId: "retry", gate: gate, eligibility: { 0 }, load: { FakeInterstitial() }
            )
            XCTAssertTrue(retried)
            XCTAssertFalse(gate.canShowInterstitialFor("retry"))
        }
    }

    /// No fill leaves the question available for a later reveal.
    func testGateHelperDoesNotMarkWhenLoaderReturnsNil() async {
        let store = RecordingStringStore(onSet: { _ in
            XCTFail("nil controller must not mark the interstitial as shown")
        })
        let gate = InterstitialGate(store: store)

        let attempted = await AdManager.showPostRevealInterstitialIfNeeded(
            questionId: "q-3",
            gate: gate,
            eligibility: { 0 },
            load: { nil }
        )

        XCTAssertFalse(attempted)
        XCTAssertTrue(gate.canShowInterstitialFor("q-3"))
    }

    @MainActor
    func testLoadCannotOutliveConsentOrForegroundEligibility() async {
        enum Change: CaseIterable { case withdrawn, background, changingPrivacy, renewedPrivacy }
        for change in Change.allCases {
            // A failed privacy change deliberately persists across launches.
            // Each case must start with an independent, eligible installation.
            defaults.removePersistentDomain(forName: suiteName)
            let privacy = AdPrivacySession(defaults: defaults)
            await privacy.refresh(update: { true }, form: { true }, requiresOptions: { true })
            var allowed = true
            var foreground = true
            var loads = 0
            let gate = InterstitialGate(store: RecordingStringStore())
            let attempted = await AdManager.showPostRevealInterstitialIfNeeded(
                questionId: "pending",
                gate: gate,
                eligibility: { privacy.eligibleRevision(canRequest: allowed, foreground: foreground) },
                load: {
                    loads += 1
                    switch change {
                    case .withdrawn: allowed = false
                    case .background: foreground = false
                    case .changingPrivacy: await privacy.changeOptions { false }
                    case .renewedPrivacy: await privacy.changeOptions { true }
                    }
                    return FakeInterstitial { XCTFail("Stale ad presented") }
                }
            )
            XCTAssertEqual(loads, 1, "Missing initial load in \(change)")
            XCTAssertFalse(attempted)
            XCTAssertTrue(gate.canShowInterstitialFor("pending"))
        }
    }

    @MainActor
    func testForegroundRefreshDoesNotDependOnConsentProgress() async {
        let state = TodayAvailability(visible: true, refreshPending: true)
        let refreshed = TodayAvailability(visible: true, refreshPending: false)
        let privacy = AdPrivacySession(defaults: defaults)
        XCTAssertTrue(state.canRefresh(loading: false))
        await privacy.refresh(
            update: {
                XCTAssertTrue(privacy.busy)
                XCTAssertTrue(state.canRefresh(loading: false))
                XCTAssertFalse(refreshed.canOfferAd(consentReady: privacy.ready))
                let attempted = await AdManager.showPostRevealInterstitialIfNeeded(
                    questionId: "pending",
                    gate: InterstitialGate(store: RecordingStringStore()),
                    eligibility: { privacy.eligibleRevision(canRequest: true, foreground: true) },
                    load: { XCTFail("No ad load during consent"); return nil }
                )
                XCTAssertFalse(attempted)
                return true
            },
            form: {
                XCTAssertTrue(state.canRefresh(loading: false))
                XCTAssertFalse(refreshed.canRefresh(loading: false))
                return true
            },
            requiresOptions: { false }
        )
        XCTAssertFalse(state.canOfferAd(consentReady: privacy.ready))
        XCTAssertFalse(refreshed.canRefresh(loading: false), "Consent completion cannot trigger another refresh")
        XCTAssertTrue(refreshed.canOfferAd(consentReady: privacy.ready))
        XCTAssertFalse(state.canRefresh(loading: true))
        XCTAssertFalse(TodayAvailability(visible: false, refreshPending: true).canRefresh(loading: false))
    }

    @MainActor
    func testPrivacyFormBlocksNewLoadsUntilDismissed() async {
        let privacy = AdPrivacySession(defaults: defaults)
        await privacy.refresh(update: { true }, form: { true }, requiresOptions: { true })
        await privacy.changeOptions {
            XCTAssertTrue(privacy.busy)
            await privacy.changeOptions { XCTFail("Opened a second form"); return true }
            let attempted = await AdManager.showPostRevealInterstitialIfNeeded(
                questionId: "privacy",
                gate: InterstitialGate(store: RecordingStringStore()),
                eligibility: { privacy.eligibleRevision(canRequest: true, foreground: true) },
                load: { XCTFail("Load started during privacy change"); return nil }
            )
            XCTAssertFalse(attempted)
            return true
        }
        XCTAssertNotNil(privacy.eligibleRevision(canRequest: true, foreground: true))
    }

    @MainActor
    func testFailedConsentCheckCannotUseStaleSDKApprovalAndCanRetry() async {
        let privacy = AdPrivacySession(defaults: defaults)
        XCTAssertNil(privacy.eligibleRevision(canRequest: true, foreground: true))
        await privacy.refresh(
            update: { false },
            form: { XCTFail("Never present after a failed update"); return true },
            requiresOptions: { true }
        )
        XCTAssertTrue(privacy.showSettings)
        XCTAssertTrue(privacy.settingsHint.contains("retry"))
        XCTAssertNil(privacy.eligibleRevision(canRequest: true, foreground: true))
        await privacy.refresh(update: { true }, form: { false }, requiresOptions: { true })
        XCTAssertFalse(privacy.ready)
        await privacy.refresh(update: { true }, form: { true }, requiresOptions: { false })
        XCTAssertTrue(privacy.ready)
        XCTAssertFalse(privacy.showSettings)
        XCTAssertNil(privacy.eligibleRevision(canRequest: false, foreground: true))
    }

    @MainActor
    func testFailedPrivacyChangeSurvivesRelaunchUntilSuccessfulUserRetry() async {
        let first = AdPrivacySession(defaults: defaults)
        await first.refresh(update: { true }, form: { true }, requiresOptions: { true })
        await first.changeOptions {
            XCTAssertTrue(AdPrivacySession(defaults: defaults).pendingOptions, "Persist before presentation")
            return false
        }
        XCTAssertTrue(first.showSettings)
        XCTAssertTrue(first.settingsHint.contains("retry"))
        XCTAssertNil(first.eligibleRevision(canRequest: true, foreground: true))

        let relaunched = AdPrivacySession(defaults: defaults)
        await relaunched.refresh(update: { true }, form: { true }, requiresOptions: { false })
        XCTAssertTrue(relaunched.showSettings)
        XCTAssertFalse(relaunched.ready)
        await relaunched.refresh(update: { true }, form: { true }, requiresOptions: { true })
        XCTAssertNil(relaunched.eligibleRevision(canRequest: true, foreground: true))
        await relaunched.changeOptions { true }
        XCTAssertNotNil(relaunched.eligibleRevision(canRequest: true, foreground: true))
        XCTAssertFalse(AdPrivacySession(defaults: defaults).pendingOptions)
    }

    @MainActor
    func testChangedOpportunityOrPresentationFailureLeavesGateAvailable() async {
        let gate = InterstitialGate(store: RecordingStringStore())
        var active = true
        let stale = await AdManager.showPostRevealInterstitialIfNeeded(
            questionId: "pending",
            gate: gate,
            allowed: { active },
            eligibility: { 0 },
            load: {
                active = false
                return FakeInterstitial { XCTFail("Presented after leaving Today") }
            }
        )
        XCTAssertFalse(stale)
        let failed = await AdManager.showPostRevealInterstitialIfNeeded(
            questionId: "pending",
            gate: gate,
            eligibility: { 0 },
            load: { FakeInterstitial(dismissed: false) }
        )
        XCTAssertFalse(failed)
        XCTAssertTrue(gate.canShowInterstitialFor("pending"))
    }
}
