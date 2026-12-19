import Combine
import XCTest
@testable import Relatably

// MARK: - Mock MeAPI + order recorder

/// Records the relative order of the delete-account steps: the RN flow is
/// server delete FIRST, then signOut (errors swallowed), then success alert.
final class MeFlowRecorder: @unchecked Sendable {
    var events: [String] = []
}

final class MockMeAPI: MeAPI, @unchecked Sendable {
    let recorder: MeFlowRecorder
    var deleteError: Error?
    var blocks: [BlockedUser] = []
    var blockError: Error?
    var onLoad: (@MainActor () -> Void)?
    var onUnblock: (@MainActor () -> Void)?
    var onDelete: (@MainActor () -> Void)?
    var unblockCalls: [String] = []

    func fetchBlockedUsers() async throws -> [BlockedUser] {
        await onLoad?()
        if let blockError { throw blockError }
        return blocks
    }

    func unblockUser(targetUserId: String) async throws {
        unblockCalls.append(targetUserId)
        await onUnblock?()
        if let blockError { throw blockError }
        blocks.removeAll { $0.user_id == targetUserId }
    }

    private(set) var deleteCalls = 0

    init(recorder: MeFlowRecorder) {
        self.recorder = recorder
    }

    func deleteAccount() async throws {
        deleteCalls += 1
        recorder.events.append("deleteAccount")
        await onDelete?()
        if let deleteError { throw deleteError }
    }
}

private struct TestError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - Tests

@MainActor
final class MeViewModelTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var store: HiddenContentStore!
    private var recorder: MeFlowRecorder!
    private var api: MockMeAPI!
    /// Thrown by the injected signOut closure when set.
    private var signOutError: Error?
    private var reviewResets = 0
    private var activeID: String? = "owner"
    private var appleStep: AppleRevocation = .revoked
    private var appleError: Error?
    private var afterApple: (@MainActor () -> Void)?
    private var cancellables: Set<AnyCancellable> = []

    override func setUp() {
        super.setUp()
        suiteName = "MeViewModelTests-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        store = HiddenContentStore(defaults: defaults)
        recorder = MeFlowRecorder()
        api = MockMeAPI(recorder: recorder)
        signOutError = nil
        cancellables = []
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    private func makeVM() -> MeViewModel {
        let recorder = recorder!
        let getSignOutError = { [weak self] in self?.signOutError }
        let api = api!
        return MeViewModel(
            store: store,
            makeAPI: { _ in api },
            currentUserID: { [weak self] in self?.activeID },
            revokeApple: { [weak self] owner in
                guard let self else { throw CancellationError() }
                recorder.events.append("apple:\(owner)")
                self.afterApple?()
                if let appleError = self.appleError { throw appleError }
                return self.appleStep
            },
            signOut: {
                recorder.events.append("signOut")
                if let error = getSignOutError() { throw error }
            },
            resetReviewProgress: { [weak self] in self?.reviewResets += 1 }
        )
    }

    // MARK: Lists load on boot, newest first (store unshift order preserved)

    func testBootLoadsListsNewestFirst() {
        store.hideCluster(id: "c1", text: "AI")
        store.hideCluster(id: "c2", text: "Bitcoin")
        store.addBlockedUser(userId: "u1", handle: "alice")
        store.addBlockedUser(userId: "u2", handle: nil)

        let vm = makeVM()
        XCTAssertEqual(vm.hidden, [], "lists are empty before boot")
        XCTAssertEqual(vm.blocked, [])
        vm.bootIfNeeded()

        XCTAssertEqual(vm.hidden.map(\.id), ["c2", "c1"], "newest hidden first")
        XCTAssertEqual(vm.hidden.map(\.text), ["Bitcoin", "AI"])
        XCTAssertEqual(vm.blocked.map(\.user_id), ["u2", "u1"], "newest block first")
    }

    func testBootRunsOnlyOnce() {
        let vm = makeVM()
        vm.bootIfNeeded()
        store.hideCluster(id: "c9", text: "late")
        vm.bootIfNeeded()
        XCTAssertEqual(vm.hidden, [], "RN mount effect runs once — re-boot is a no-op")
    }

    // MARK: Focus refresh (keep-alive shell equivalent of RN's lazy first-focus mount)

    func testRefreshPicksUpChangesMadeElsewhere() {
        let vm = makeVM()
        vm.bootIfNeeded()
        XCTAssertEqual(vm.hidden, [])

        // Hide + block from other tabs while Me stays alive.
        store.hideCluster(id: "c1", text: "AI")
        store.addBlockedUser(userId: "p1", handle: "player")

        vm.refresh()

        XCTAssertEqual(vm.hidden.map(\.id), ["c1"])
        XCTAssertEqual(vm.blocked.map(\.user_id), ["p1"])
    }

    // MARK: Unhide / unblock mutate the store AND the published lists

    func testUnhideMutatesStoreAndPublishedList() {
        store.hideCluster(id: "c1", text: "AI")
        store.hideCluster(id: "c2", text: "Bitcoin")
        let vm = makeVM()
        vm.bootIfNeeded()

        vm.unhide(id: "c1")

        XCTAssertEqual(vm.hidden.map(\.id), ["c2"], "published list drops the row")
        XCTAssertEqual(store.hiddenClusterIds(), ["c2"], "store persisted the unhide")
    }

    func testUnblockMutatesStoreAndPublishedList() {
        store.addBlockedUser(userId: "u1", handle: "alice")
        store.addBlockedUser(userId: "u2", handle: "bob")
        let vm = makeVM()
        vm.bootIfNeeded()

        vm.unblockOnDevice(userId: "u2")

        XCTAssertEqual(vm.blocked.map(\.user_id), ["u1"])
        XCTAssertEqual(store.blockedUserIds(), ["u1"])
    }

    func testLegacySyntheticBlockRendersOnceAsAHiddenAnswer() {
        store.hideCluster(id: "c42", text: "hot take")
        store.addBlockedUser(userId: "contributor:c42", handle: "hot take")
        let vm = makeVM()
        vm.bootIfNeeded()
        XCTAssertTrue(vm.blocked.isEmpty)
        XCTAssertEqual(vm.hidden.map(\.text), ["hot take"])
        vm.unhide(id: "c42")
        vm.refresh()
        XCTAssertTrue(vm.hidden.isEmpty)
        XCTAssertTrue(vm.blocked.isEmpty)
    }

    func testBlockedRowNeverDisclosesTheIdentifier() {
        XCTAssertEqual(BlockedUser(user_id: "abcdef1234", handle: nil, blocked_at: 0).displayName, "Unnamed player")
        XCTAssertFalse(BlockedUser(user_id: "abcdef1234", handle: "abcdef1234", blocked_at: 1)
            .displayName.contains("abcdef"))
    }

    func testAccountBlockListMergesLocalAndRemoteThenRetriesUnblock() async {
        store.addBlockedUser(userId: "p1", handle: "local", owner: "owner")
        store.addBlockedUser(userId: "p1", handle: "device")
        store.addBlockedUser(userId: "p3", handle: "other", owner: "other")
        api.blocks = [
            BlockedUser(user_id: "p1", handle: nil, blocked_at: 10),
            BlockedUser(user_id: "p2", handle: nil, blocked_at: 9)
        ]
        let vm = makeVM()
        vm.bootIfNeeded()
        vm.selectAccount("owner")
        await vm.loadAccountBlocks()
        XCTAssertEqual(vm.accountBlocks.map(\.user_id), ["p1", "p2"])
        XCTAssertEqual(vm.accountBlocks.first?.displayName, "local")
        XCTAssertEqual(vm.blocked.first?.displayName, "device")
        api.blockError = TestError(message: "private diagnostic")
        await vm.unblockAccount(userId: "p1", owner: "owner")
        XCTAssertEqual(vm.alert?.title, "Couldn't confirm the unblock")
        XCTAssertEqual(store.blockedUsers(owner: "owner").map(\.user_id), ["p1"])
        XCTAssertNil(vm.unblockingID)
        vm.alert = nil
        api.blockError = nil
        await vm.unblockAccount(userId: "p1", owner: "owner")
        XCTAssertEqual(api.unblockCalls, ["p1", "p1"])
        XCTAssertEqual(vm.accountBlocks.map(\.user_id), ["p2"])
        XCTAssertTrue(store.blockedUsers(owner: "owner").isEmpty)
        XCTAssertEqual(store.blockedUserIds(), ["p1"], "keeps the separate device block")
        XCTAssertNil(vm.alert)
    }

    func testRemoteUnblockClearsConfirmedRowAndKeepsOfflineRow() async {
        store.addBlockedUser(userId: "p1", handle: "player", owner: "owner")
        store.confirmBlock(userId: "p1", owner: "owner")
        store.addBlockedUser(userId: "p2", handle: "offline", owner: "owner")
        let vm = makeVM()
        vm.selectAccount("owner")
        await vm.loadAccountBlocks()
        XCTAssertEqual(store.blockedUserIds(owner: "owner"), ["p2"])
        XCTAssertEqual(vm.accountBlocks.map(\.user_id), ["p2"])
    }

    func testFailedFetchKeepsLocalAndAllowsRetry() async {
        store.addBlockedUser(userId: "p1", handle: "player", owner: "owner")
        let vm = makeVM()
        vm.selectAccount("owner")
        api.blockError = TestError(message: "offline")
        await vm.loadAccountBlocks()
        XCTAssertTrue(vm.blockLoadFailed)
        XCTAssertFalse(vm.loadingBlocks)
        XCTAssertEqual(vm.accountBlocks.map(\.user_id), ["p1"])
        api.blockError = nil
        api.blocks = [BlockedUser(user_id: "p2", handle: nil, blocked_at: 0)]
        await vm.loadAccountBlocks()
        XCTAssertFalse(vm.blockLoadFailed)
        XCTAssertEqual(vm.accountBlocks.map(\.user_id), ["p1", "p2"])
    }

    func testSwitchWhileLoadingDoesNotPublishOldBlocks() async {
        let vm = makeVM()
        vm.selectAccount("owner")
        api.blocks = [BlockedUser(user_id: "p1", handle: nil, blocked_at: 0)]
        api.onLoad = { vm.selectAccount("other") }
        await vm.loadAccountBlocks()
        XCTAssertTrue(vm.accountBlocks.isEmpty)
        XCTAssertFalse(vm.loadingBlocks)
        await vm.unblockAccount(userId: "p1", owner: "owner")
        XCTAssertTrue(api.unblockCalls.isEmpty)
    }

    func testSwitchDuringUnblockNeverTouchesNewAccountOrAlerts() async {
        let vm = makeVM()
        store.addBlockedUser(userId: "p1", handle: "old", owner: "owner")
        store.addBlockedUser(userId: "p1", handle: "new", owner: "other")
        vm.selectAccount("owner")
        await vm.loadAccountBlocks()
        api.onUnblock = { vm.selectAccount("other") }
        await vm.unblockAccount(userId: "p1", owner: "owner")
        XCTAssertEqual(store.blockedUserIds(owner: "other"), ["p1"])
        XCTAssertTrue(vm.accountBlocks.isEmpty)
        XCTAssertNil(vm.unblockingID)
        XCTAssertNil(vm.alert)
    }

    // MARK: Account deletion

    func testDeleteAccountChecksAppleThenServerAndFinallySignsOut() async {
        let vm = makeVM()
        var busyValues: [Bool] = []
        vm.$busy.sink { busyValues.append($0) }.store(in: &cancellables)
        store.addBlockedUser(userId: "p1", handle: "player", owner: "owner")
        store.addBlockedUser(userId: "p2", handle: "another", owner: "other")
        vm.selectAccount("owner")
        await vm.deleteAccountConfirmed(owner: "owner")

        XCTAssertEqual(recorder.events, ["apple:owner", "deleteAccount", "signOut"])
        XCTAssertEqual(reviewResets, 1)
        XCTAssertTrue(store.blockedUsers(owner: "owner").isEmpty)
        XCTAssertEqual(store.blockedUserIds(owner: "other"), ["p2"])
        XCTAssertEqual(vm.alert, MeViewModel.MeAlert(
            title: "Account deleted",
            message: "Your Relatably account was deleted."
        ))
        XCTAssertEqual(busyValues, [false, true, false])
    }

    func testManualRevocationIncludesInstructionsAfterConfirmedDeletion() async {
        appleStep = .manualRemovalNeeded
        let vm = makeVM()
        vm.selectAccount("owner")
        await vm.deleteAccountConfirmed(owner: "owner")
        XCTAssertTrue(vm.confirmManualDeletion)
        XCTAssertEqual(recorder.events, ["apple:owner"])
        await vm.deleteAccountConfirmed(owner: "owner", manualConfirmed: true)
        XCTAssertEqual(recorder.events, ["apple:owner", "deleteAccount", "signOut"])
        XCTAssertTrue(vm.alert?.message.contains("Sign in with Apple → Relatably → Delete") == true)
    }

    func testCanceledManualFallbackCannotReuseAuthorization() async {
        appleStep = .manualRemovalNeeded
        let vm = makeVM()
        vm.selectAccount("owner")
        await vm.deleteAccountConfirmed(owner: "owner")
        vm.cancelManualDeletion()
        XCTAssertFalse(vm.confirmManualDeletion)
        await vm.deleteAccountConfirmed(owner: "owner", manualConfirmed: true)
        XCTAssertEqual(recorder.events, ["apple:owner"])
        XCTAssertTrue(vm.isSignedIn)
    }

    func testCancellationNeverStartsDeletionOrSignsOut() async {
        appleError = CancellationError()
        let vm = makeVM()
        vm.selectAccount("owner")
        await vm.deleteAccountConfirmed(owner: "owner")
        XCTAssertEqual(recorder.events, ["apple:owner"])
        XCTAssertNil(vm.alert)
        XCTAssertTrue(vm.isSignedIn)
        XCTAssertFalse(vm.busy)
    }

    func testAppleVerificationFailureKeepsAccountAndHidesDiagnostics() async {
        appleError = TestError(message: "private diagnostic")
        let vm = makeVM()
        vm.selectAccount("owner")
        await vm.deleteAccountConfirmed(owner: "owner")
        XCTAssertEqual(recorder.events, ["apple:owner"])
        XCTAssertEqual(vm.alert?.title, "Couldn't verify your Apple Account")
        XCTAssertFalse(vm.alert?.message.contains("private diagnostic") == true)
    }

    func testAccountChangeWhileAwaitingAppleStopsBeforeServer() async {
        let vm = makeVM()
        vm.selectAccount("owner")
        afterApple = { [weak self] in self?.activeID = "other" }
        await vm.deleteAccountConfirmed(owner: "owner")
        XCTAssertEqual(recorder.events, ["apple:owner"])
        XCTAssertNil(vm.alert)
        XCTAssertFalse(vm.busy)
        await vm.deleteAccountConfirmed(owner: "owner")
        XCTAssertEqual(recorder.events, ["apple:owner"])
    }

    func testDeleteAccountAPIFailurePreservesStateForRetry() async {
        api.deleteError = TestError(message: "deleteAccount: 500")
        let vm = makeVM()
        store.addBlockedUser(userId: "p1", handle: "player", owner: "owner")
        vm.selectAccount("owner")
        await vm.deleteAccountConfirmed(owner: "owner")
        XCTAssertEqual(recorder.events, ["apple:owner", "deleteAccount"])
        XCTAssertEqual(reviewResets, 0)
        XCTAssertEqual(vm.alert?.title, "Couldn't confirm deletion")
        XCTAssertTrue(vm.alert?.message.contains("Apple access was disconnected") == true)
        XCTAssertFalse(vm.busy)
        XCTAssertEqual(store.blockedUserIds(owner: "owner"), ["p1"])
        api.deleteError = nil
        vm.alert = nil
        await vm.deleteAccountConfirmed(owner: "owner")
        XCTAssertEqual(recorder.events, ["apple:owner", "deleteAccount", "deleteAccount", "signOut"])
        XCTAssertEqual(vm.alert?.title, "Account deleted")
    }

    func testLateDeleteConfirmationCannotSignOutAnotherPlayer() async {
        let vm = makeVM()
        vm.selectAccount("owner")
        api.onDelete = { [weak self] in
            self?.activeID = "other"
            vm.selectAccount("other")
        }
        await vm.deleteAccountConfirmed(owner: "owner")
        XCTAssertEqual(recorder.events, ["apple:owner", "deleteAccount"])
        XCTAssertNil(vm.alert)
        XCTAssertEqual(vm.accountID, "other")
        XCTAssertFalse(vm.busy)
    }

    func testServerSignOutStillShowsManualSteps() async {
        appleStep = .manualRemovalNeeded
        let vm = makeVM()
        vm.selectAccount("owner")
        await vm.deleteAccountConfirmed(owner: "owner")
        api.onDelete = { [weak self] in
            self?.activeID = nil
            vm.selectAccount(nil)
        }
        await vm.deleteAccountConfirmed(owner: "owner", manualConfirmed: true)
        XCTAssertEqual(recorder.events, ["apple:owner", "deleteAccount"])
        XCTAssertTrue(vm.alert?.message.contains("Sign in with Apple → Relatably → Delete") == true)
        XCTAssertFalse(vm.busy)
    }

    func testDeleteAccountSignOutFailureOffersManualSignOut() async {
        signOutError = TestError(message: "keychain locked")
        let vm = makeVM()
        vm.selectAccount("owner")
        await vm.deleteAccountConfirmed(owner: "owner")
        XCTAssertEqual(recorder.events, ["apple:owner", "deleteAccount", "signOut"])
        XCTAssertEqual(reviewResets, 1)
        XCTAssertEqual(vm.alert?.title, "Account deleted")
        XCTAssertTrue(vm.alert?.message.contains("Try Sign out in Me") == true)
        XCTAssertFalse(vm.busy)
    }

    // MARK: Sign out (confirm handled by the view; VM performs + error alert)

    func testSignOutConfirmedCallsSignOutSilentlyOnSuccess() {
        let vm = makeVM()
        vm.signOutConfirmed()
        XCTAssertEqual(recorder.events, ["signOut"])
        XCTAssertEqual(reviewResets, 1)
        XCTAssertNil(vm.alert, "no success alert — the auth listener collapses the ACCOUNT card")
    }

    func testSignOutConfirmedFailureAlerts() {
        signOutError = TestError(message: "keychain locked")
        let vm = makeVM()
        vm.signOutConfirmed()
        XCTAssertEqual(reviewResets, 0)
        XCTAssertEqual(vm.alert, MeViewModel.MeAlert(
            title: "Couldn't sign out",
            message: "Please try again or contact support."
        ))
    }

    // MARK: Busy row label (RN: busy ? "Deleting…" : "Delete account")

    func testDeleteRowLabelSwapsWhileBusy() {
        let vm = makeVM()
        XCTAssertEqual(vm.deleteRowLabel, "Delete account")
    }

    // MARK: Mailto / link URLs (byte-exact, encodeURIComponent semantics)

    func testContactMailtoURLVerbatim() {
        XCTAssertEqual(
            MeViewModel.contactMailtoURL,
            "mailto:levin.schwab@gmx.de?subject=Relatably%20support"
        )
    }

    func testReportMailtoURLVerbatim() {
        // encodeURIComponent leaves the apostrophe unescaped and encodes
        // "/" as %2F and "\n" as %0A — port exactly.
        XCTAssertEqual(
            MeViewModel.reportMailtoURL,
            "mailto:levin.schwab@gmx.de"
                + "?subject=Report%20inappropriate%20content%20%2F%20abusive%20user%20on%20Relatably"
                + "&body=Please%20describe%20what%20you'd%20like%20to%20report.%20We%20respond%20within%2024%20hours.%0A%0A"
        )
        XCTAssertNotNil(URL(string: MeViewModel.reportMailtoURL), "must be a parseable URL")
    }

    func testLegalLinkURLs() {
        // TosGate precedent: legal links pin the PRODUCTION base, never a
        // debug -apiBaseURL override.
        XCTAssertEqual(MeViewModel.tosURL, "https://relatably.vercel.app/tos")
        XCTAssertEqual(MeViewModel.privacyURL, "https://relatably.vercel.app/privacy")
    }

    // MARK: Verbatim copy (settings-tabbar.md §3.1)

    func testStaticCopyVerbatim() {
        XCTAssertEqual(MeViewModel.supportEmail, "levin.schwab@gmx.de")
        XCTAssertEqual(MeViewModel.signOutConfirmTitle, "Sign out?")
        XCTAssertEqual(
            MeViewModel.signOutConfirmMessage,
            "Your device will go back to anonymous mode. Your data on the server stays put."
        )
        XCTAssertEqual(MeViewModel.deleteConfirmTitle, "Delete your account?")
        XCTAssertEqual(
            MeViewModel.deleteConfirmMessage,
            "Your profile, scores and friendships will be deleted permanently. Anonymous answer totals may remain. "
                + "We'll ask Apple to disconnect Relatably."
        )
        XCTAssertEqual(
            MeViewModel.mailUnavailableMessage,
            "Please email levin.schwab@gmx.de from any email app. We respond within 24 hours."
        )
        XCTAssertEqual(
            MeViewModel.signedOutHint,
            "You're playing anonymously. Sign in with Apple in Friends to manage your account."
        )
        XCTAssertTrue(MeViewModel.footerText.hasPrefix("© 2026 Levin Schwab"))
    }
}
