import XCTest
@testable import Relatably

// Task 9 — Today state machine tests (docs/superpowers/plans/rn-extraction/home-flow.md
// §2 state machine, §10 test vectors, §11 edge cases + the plan's 12 s boot watchdog,
// THE fix for App Store rejection 2.1(a)).

// MARK: - Mock HomeAPI

/// Scriptable HomeAPI double. All access happens on the main actor (the VM is
/// @MainActor and every call site is a main-actor task), hence @unchecked Sendable.
final class MockHomeAPI: HomeAPI, @unchecked Sendable {

    var yesterdayResult: Result<Yesterday?, Error> = .success(nil)
    var voteResult: Result<CurrentVote?, Error> = .success(nil)
    private(set) var voteOwners: [VoteOwner] = []
    private(set) var voteTokens: [String?] = []
    private(set) var voteQuestions: [String] = []
    var beforeVoteReturns: (@MainActor () async -> Void)?
    var todayResult: Result<TodayQuestion, Error> = .success(
        TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")
    )
    var archiveResult: Result<ArchivePage, Error> = .success(
        ArchivePage(tiles: [], nextCursor: nil)
    )
    var submitResult: Result<SubmitResponse, Error> = .success(
        SubmitResponse(clusterId: "c-1", submissionCount: 7, normalizedText: "tacos", submissionId: "s-1")
    )

    /// When true, fetchTodayQuestion parks on a never-resuming continuation —
    /// the plan's "STALLED API" watchdog vector.
    var stallToday = false

    private(set) var yesterdayTokens: [String?] = []
    private(set) var todayCallCount = 0
    private(set) var archiveCallCount = 0
    private(set) var submitRequests: [SubmitRequest] = []

    /// Called at the top of fetchTodayQuestion — used to record call order
    /// for the reveal-complete ordering test.
    var onFetchToday: (() -> Void)?
    var beforeSubmitReturns: (@MainActor () async -> Void)?

    func fetchYesterday(deviceToken: String?, owner: VoteOwner) async throws -> Yesterday? {
        yesterdayTokens.append(deviceToken)
        return try yesterdayResult.get()
    }

    func fetchTodayQuestion() async throws -> TodayQuestion {
        todayCallCount += 1
        onFetchToday?()
        if stallToday {
            await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
        }
        return try todayResult.get()
    }

    func fetchArchive(cursor: String?) async throws -> ArchivePage {
        archiveCallCount += 1
        return try archiveResult.get()
    }

    func fetchCurrentVote(questionId: String, deviceToken: String?, owner: VoteOwner) async throws -> CurrentVote? {
        voteOwners.append(owner)
        voteTokens.append(deviceToken)
        voteQuestions.append(questionId)
        let result = voteResult
        await beforeVoteReturns?()
        return try result.get()
    }

    func submitAnswer(_ request: SubmitRequest, owner: VoteOwner) async throws -> SubmitResponse {
        submitRequests.append(request)
        await beforeSubmitReturns?()
        return try submitResult.get()
    }
}

// MARK: - Fixtures

private let winner = YesterdayCluster(
    id: "yc-1", canonicalText: "toast", submissionCount: 3, finalRank: 1, finalPctOfTotal: 1
)

private let answeredYesterday = Yesterday(
    id: "y-1",
    text: "YESTERDAY'S QUESTION",
    topClusters: [winner],
    selfClusterId: "yc-1"
)

private let unansweredYesterday = Yesterday(
    id: "y-1",
    text: "YESTERDAY'S QUESTION",
    topClusters: [],
    selfClusterId: nil
)

private let archiveTile = ArchiveTile(
    questionId: "q-archived",
    questionText: "AN OLDER QUESTION",
    verdictText: "the world said — tacos",
    topClusters: ["tacos"],
    createdAt: "2026-07-01T00:00:00Z"
)

// MARK: - Tests

@MainActor
final class HomeViewModelTests: XCTestCase {

    private var api: MockHomeAPI!
    private var revealStoreBacking: InMemoryStringStore!
    private var deviceStoreBacking: InMemoryStringStore!
    private var hiddenStore: HiddenContentStore!
    private var defaultsName: String!

    override func setUp() {
        super.setUp()
        api = MockHomeAPI()
        revealStoreBacking = InMemoryStringStore()
        deviceStoreBacking = InMemoryStringStore()
        defaultsName = "HomeViewModelTests-\(UUID().uuidString)"
        hiddenStore = HiddenContentStore(defaults: UserDefaults(suiteName: defaultsName)!)
    }

    override func tearDown() {
        hiddenStore.defaults.removePersistentDomain(forName: defaultsName)
        super.tearDown()
    }

    private func makeVM(
        deviceStore: StringStore? = nil,
        clusters: [WordcloudCluster] = [],
        identity: @escaping () -> String? = { nil },
        watchdogInterval: TimeInterval? = nil
    ) -> HomeViewModel {
        let deviceTokenProvider = DeviceTokenProvider(
            store: deviceStore ?? deviceStoreBacking!,
            makeToken: { "TEST-IFV" }
        )
        return HomeViewModel(
            api: api,
            deviceTokenProvider: deviceTokenProvider,
            revealStore: RevealStore(store: revealStoreBacking),
            clusterSource: StaticClusterSource(clusters: clusters),
            hiddenStore: hiddenStore,
            identityProvider: identity,
            watchdogInterval: watchdogInterval ?? HomeViewModel.defaultWatchdogInterval
        )
    }

    /// Polls on the main actor until `condition` holds or `timeout` elapses.
    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: @escaping () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    // MARK: Vote ownership while secure storage is unavailable

    func testLockedGuestCanReadPublicQuestionAndRetryWithoutLosingOrSendingDraft() async {
        let store = RecoverableTokenStore()
        store.stored = "original"
        store.locked = true
        let vm = makeVM(deviceStore: store)
        await vm.boot().value
        guard case .question = vm.phase else { return XCTFail("Public question should load") }
        XCTAssertEqual(vm.errorMsg, HomeViewModel.storageError)
        XCTAssertEqual(vm.displayError, HomeViewModel.storageMessage)
        vm.text = "  draft  "
        await vm.submit(answer: vm.text)
        await vm.retryStorage()
        XCTAssertTrue(api.yesterdayTokens.isEmpty)
        XCTAssertTrue(api.voteQuestions.isEmpty)
        XCTAssertTrue(api.submitRequests.isEmpty)
        XCTAssertEqual(store.writes, 0)
        store.locked = false
        await vm.retryStorage()
        XCTAssertNil(vm.errorMsg)
        XCTAssertFalse(vm.checkingStorage)
        XCTAssertEqual(vm.text, "  draft  ")
        XCTAssertEqual(api.voteTokens, ["original"])
        XCTAssertTrue(api.submitRequests.isEmpty)
        await vm.submit(answer: vm.text)
        XCTAssertEqual(api.submitRequests.map(\.deviceToken), ["original"])
    }

    func testUnlockWithUnavailableLookupKeepsDraftAndRemovesStorageWarning() async {
        let store = RecoverableTokenStore()
        store.stored = "original"
        store.locked = true
        let vm = makeVM(deviceStore: store)
        await vm.boot().value
        vm.text = "draft"
        api.voteResult = .failure(APIError.http(404))
        store.locked = false
        await vm.retryStorage()
        XCTAssertEqual(api.voteTokens, ["original"])
        XCTAssertNil(vm.errorMsg)
        XCTAssertEqual(vm.text, "draft")
        XCTAssertTrue(api.submitRequests.isEmpty)
        await vm.submit(answer: vm.text)
        XCTAssertEqual(api.submitRequests.map(\.deviceToken), ["original"])
    }

    func testFailedGuestWriteAfterBootStopsSubmitUntilStorageIsVerified() async {
        let store = RecoverableTokenStore()
        let vm = makeVM(deviceStore: store)
        await vm.boot().value
        store.stored = nil
        store.writeFails = true
        await vm.submit(answer: "draft")
        XCTAssertEqual(vm.errorMsg, HomeViewModel.storageError)
        XCTAssertEqual(vm.text, "draft")
        XCTAssertFalse(vm.isSubmitting)
        await vm.retryStorage()
        XCTAssertEqual(api.voteQuestions, ["q-today"])
        XCTAssertTrue(api.submitRequests.isEmpty)
        store.writeFails = false
        await vm.retryStorage()
        XCTAssertNil(vm.errorMsg)
        XCTAssertTrue(api.submitRequests.isEmpty)
        await vm.submit(answer: vm.text)
        XCTAssertEqual(api.submitRequests.count, 1)
        XCTAssertEqual(api.submitRequests.first?.deviceToken, store.stored)
    }

    func testFailedGuestWriteAtBootKeepsArchiveAccessibleWithoutOwnershipRequests() async {
        let store = RecoverableTokenStore()
        store.writeFails = true
        api.todayResult = .failure(APIError.http(404))
        api.archiveResult = .success(ArchivePage(tiles: [archiveTile], nextCursor: nil))
        let vm = makeVM(deviceStore: store)
        await vm.boot().value
        XCTAssertTrue(vm.exploringPast)
        XCTAssertTrue(api.yesterdayTokens.isEmpty)
        XCTAssertTrue(api.voteQuestions.isEmpty)
        await vm.submit(answer: "draft")
        XCTAssertTrue(api.submitRequests.isEmpty)
    }

    func testRetryWithNoDraftRecoversYesterdayAfterUnlock() async {
        let store = RecoverableTokenStore()
        store.locked = true
        api.yesterdayResult = .success(answeredYesterday)
        let vm = makeVM(deviceStore: store)
        await vm.boot().value
        XCTAssertTrue(api.yesterdayTokens.isEmpty)
        store.locked = false
        await vm.retryStorage()
        XCTAssertEqual(vm.phase, .reveal(answeredYesterday))
        XCTAssertEqual(api.yesterdayTokens, ["TEST-IFV"])
        XCTAssertNil(vm.errorMsg)
    }

    func testLockedGuestRetainsExistingVoteAndCannotSendDeleteUntilRecovered() async throws {
        let store = RecoverableTokenStore()
        store.stored = "original"
        let provider = DeviceTokenProvider(store: store)
        let vm = makeVM(deviceStore: store)
        api.voteResult = .success(CurrentVote(submissionId: "s", clusterId: "c"))
        await vm.boot().value
        store.locked = true
        await vm.refreshOnForeground()
        XCTAssertEqual(api.voteQuestions, ["q-today"])
        XCTAssertEqual(vm.errorMsg, HomeViewModel.storageError)
        do {
            try await WordcloudView.sendDelete(submissionId: "s", owner: vm.voteOwner, provider: provider) { _, _, _ in
                XCTFail("Guest deletion requires durable ownership")
            }
            XCTFail("Deletion should be unavailable")
        } catch VoteTokenError.unavailable {}
        XCTAssertEqual(vm.selfSubmissionId, "s")
        store.locked = false
        api.voteResult = .failure(URLError(.notConnectedToInternet))
        await vm.retryStorage()
        XCTAssertNil(vm.errorMsg)
        XCTAssertEqual(vm.selfSubmissionId, "s")
        var sent = false
        try await WordcloudView.sendDelete(submissionId: "s", owner: vm.voteOwner, provider: provider) { id, token, owner in
            sent = true
            XCTAssertEqual(id, "s")
            XCTAssertEqual(token, "original")
            XCTAssertNil(owner.userID)
        }
        XCTAssertTrue(sent)
    }

    func testAccountOnlyReadAndDeletionWorkButAnEmptyLookupCannotEraseDeviceVote() async throws {
        let store = RecoverableTokenStore()
        store.locked = true
        let vm = makeVM(deviceStore: store, identity: { "player" })
        api.voteResult = .success(CurrentVote(submissionId: "s", clusterId: "c"))
        await vm.boot().value
        XCTAssertEqual(api.voteOwners, [VoteOwner(userID: "player")])
        XCTAssertEqual(api.voteTokens, [nil])
        XCTAssertEqual(api.yesterdayTokens, [nil])
        XCTAssertEqual(vm.selfSubmissionId, "s")
        XCTAssertNil(vm.errorMsg)
        api.voteResult = .success(nil)
        await vm.refreshOnForeground()
        XCTAssertEqual(vm.errorMsg, HomeViewModel.storageError)
        XCTAssertEqual(vm.selfSubmissionId, "s")
        var sent = false
        try await WordcloudView.sendDelete(
            submissionId: "s", owner: vm.voteOwner, provider: DeviceTokenProvider(store: store)
        ) { _, token, owner in
            sent = true
            XCTAssertNil(token)
            XCTAssertEqual(owner.userID, "player")
        }
        XCTAssertTrue(sent)
    }

    // MARK: Boot

    func testReturnsToExistingVoteWithDeleteIDsAndNoSyntheticShareOrReview() async {
        api.voteResult = .success(CurrentVote(submissionId: "s", clusterId: "c"))
        let vm = makeVM(identity: { "signed-in" })
        await vm.boot().value
        guard case .wordcloud = vm.phase else { return XCTFail("Expected to restore vote directly") }
        XCTAssertEqual(api.voteOwners, [VoteOwner(userID: "signed-in")])
        XCTAssertEqual(vm.selfSubmissionId, "s")
        XCTAssertEqual(vm.selfClusterId, "c")
        XCTAssertTrue(vm.text.isEmpty)
        XCTAssertNil(vm.submitResponse)
        XCTAssertFalse(vm.hasLiveAnswerCloud(excluding: []))
        vm.answerDeleted()
        guard case .question = vm.phase else { return XCTFail("Expected new answer after deletion") }
        XCTAssertNil(vm.selfSubmissionId)
        XCTAssertTrue(api.submitRequests.isEmpty)
    }

    func testSameDropForegroundRestoresSecondDeviceVoteAndClearsItOnlyAfterConfirmedDeletion() async {
        let vm = makeVM()
        api.voteResult = .failure(APIError.http(404))
        await vm.boot().value
        guard case .question = vm.phase else { return XCTFail("Old server must still allow voting") }
        vm.text = "unsent draft"
        api.voteResult = .success(CurrentVote(submissionId: "s", clusterId: "c"))
        await vm.refreshOnForeground()
        XCTAssertEqual(vm.selfSubmissionId, "s")
        XCTAssertEqual(vm.text, "")
        for error in [APIError.http(404), .http(500), .invalidResponse] {
            api.voteResult = .failure(error)
            await vm.refreshOnForeground()
            XCTAssertEqual(vm.selfSubmissionId, "s")
        }
        api.voteResult = .success(nil)
        await vm.refreshOnForeground()
        XCTAssertNil(vm.selfSubmissionId)
        guard case .question = vm.phase else { return XCTFail("Deleted vote must allow a new answer") }
        await vm.submit(answer: "new")
        XCTAssertEqual(vm.selfSubmissionId, "s-1")
    }

    func testOldVoteLookupCannotReplaceANewSubmissionOrUndoDeletion() async {
        let vm = makeVM()
        await vm.boot().value
        api.beforeVoteReturns = { [weak api] in
            api?.beforeVoteReturns = nil
            await vm.submit(answer: "fresh")
        }
        await vm.refreshOnForeground()
        XCTAssertEqual(vm.selfSubmissionId, "s-1")
        api.voteResult = .success(CurrentVote(submissionId: "s-1", clusterId: "c-1"))
        api.beforeVoteReturns = { [weak api] in
            api?.beforeVoteReturns = nil
            vm.answerDeleted()
        }
        await vm.refreshOnForeground()
        XCTAssertNil(vm.selfSubmissionId)
        XCTAssertTrue(vm.text.isEmpty)
    }

    func testVoteLookupDuringAccountChangeCannotRestoreThePreviousOwner() async {
        var user: String? = "one"
        let vm = makeVM(identity: { user })
        api.voteResult = .success(CurrentVote(submissionId: "old", clusterId: "one"))
        api.beforeVoteReturns = { [weak api] in
            api?.beforeVoteReturns = nil
            api?.voteResult = .success(CurrentVote(submissionId: "new", clusterId: "two"))
            user = "two"
            vm.accountDidChange()
        }
        await vm.boot().value
        let restored = await waitUntil { vm.selfSubmissionId == "new" }
        XCTAssertTrue(restored)
        XCTAssertEqual(api.voteOwners, [VoteOwner(userID: "one"), VoteOwner(userID: "two")])
        api.voteResult = .success(nil)
        user = nil
        vm.accountDidChange()
        let guest = await waitUntil { vm.question != nil }
        XCTAssertTrue(guest)
        XCTAssertNil(vm.selfSubmissionId)
        XCTAssertEqual(api.voteOwners.last, VoteOwner(userID: nil))
    }

    func testVoteLookupRechecksClosedQuestionOnceAndCanRecoverAnAlreadyAnsweredConflict() async {
        api.voteResult = .failure(APIError.http(409))
        api.beforeVoteReturns = { [weak api] in
            api?.beforeVoteReturns = nil
            api?.todayResult = .success(TodayQuestion(id: "next", text: "Next"))
            api?.voteResult = .success(nil)
        }
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(api.voteQuestions, ["q-today", "next"])
        api.submitResult = .failure(APIError.server("already answered"))
        api.voteResult = .success(CurrentVote(submissionId: "other-device", clusterId: "other"))
        await vm.submit(answer: "miss")
        XCTAssertNil(vm.errorMsg)
        XCTAssertEqual(vm.selfSubmissionId, "other-device")
        XCTAssertTrue(vm.text.isEmpty)
    }

    func testHiddenWinnerOrMissingFirstRankSuppressesRevealIncludingOnForeground() async {
        let second = YesterdayCluster(id: "second", canonicalText: "pie", submissionCount: 1,
                                      finalRank: 2, finalPctOfTotal: 0.1)
        api.yesterdayResult = .success(Yesterday(id: "y", text: "question", topClusters: [second], selfClusterId: "mine"))
        let vm = makeVM()
        await vm.boot().value
        XCTAssertNil(vm.yesterday)
        api.yesterdayResult = .success(answeredYesterday)
        await vm.boot().value
        XCTAssertEqual(vm.phase, .reveal(answeredYesterday))
        hiddenStore.hideCluster(id: winner.id, text: winner.canonicalText)
        await vm.refreshOnForeground()
        let loaded = await waitUntil { vm.question != nil }
        XCTAssertTrue(loaded)
        XCTAssertNil(vm.yesterday)
        await vm.boot().value
        XCTAssertNil(vm.yesterday)
    }

    func testHiddenRunnerUpDoesNotChangeTheRemainingRanks() async {
        let second = YesterdayCluster(id: "two", canonicalText: "pie", submissionCount: 2,
                                      finalRank: 2, finalPctOfTotal: 0.2)
        let third = YesterdayCluster(id: "three", canonicalText: "cake", submissionCount: 1,
                                     finalRank: 3, finalPctOfTotal: 0.1)
        api.yesterdayResult = .success(Yesterday(id: "y", text: "question",
                                                 topClusters: [winner, second, third], selfClusterId: third.id))
        hiddenStore.hideCluster(id: second.id, text: second.canonicalText)
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.yesterday?.topClusters, [winner, third])
        XCTAssertEqual(vm.yesterday?.selfClusterId, third.id)
        let before = vm.yesterday?.revealPresentationID
        XCTAssertEqual(before, ["y", winner.id, third.id])
        hiddenStore.unhideCluster(id: second.id)
        vm.refreshHiddenContent()
        XCTAssertEqual(vm.yesterday?.revealPresentationID, ["y", winner.id, second.id, third.id])
        XCTAssertNotEqual(vm.yesterday?.revealPresentationID, before)
        XCTAssertEqual(api.yesterdayTokens.count, 1)
        XCTAssertEqual(api.todayCallCount, 0)
    }

    func testReturningFromArchiveHidesWinnerLocallyUntilUnhiddenOrSkipped() async {
        api.yesterdayResult = .success(answeredYesterday)
        let vm = makeVM()
        await vm.boot().value
        hiddenStore.hideCluster(id: winner.id, text: winner.canonicalText)
        vm.refreshHiddenContent()
        XCTAssertEqual(vm.phase, .hiddenReveal)
        XCTAssertNil(vm.yesterday)
        hiddenStore.unhideCluster(id: winner.id)
        vm.refreshHiddenContent()
        XCTAssertEqual(vm.phase, .reveal(answeredYesterday))
        hiddenStore.hideCluster(id: winner.id, text: winner.canonicalText)
        vm.refreshHiddenContent()
        XCTAssertEqual(api.yesterdayTokens.count, 1)
        XCTAssertEqual(api.todayCallCount, 0)
        vm.setRevealAdEligibility(true)
        vm.postRevealHook = { _, _ in XCTFail("No ad after a suppressed reveal"); return false }
        await vm.revealComplete().value
        XCTAssertNotNil(vm.question)
        XCTAssertEqual(api.todayCallCount, 1)
    }

    func testReturningToCloudAppliesArchiveHidesAndMeUnhidesWithoutReloading() async {
        let mine = WordcloudCluster(id: "c-1", text: "mine", count: 2)
        let peer = WordcloudCluster(id: "peer", text: "other", count: 1)
        let vm = makeVM(clusters: [mine, peer])
        await vm.boot().value
        let delivered = await waitUntil { vm.visibleClusters.count == 2 }
        XCTAssertTrue(delivered)
        await vm.submit(answer: "mine")
        hiddenStore.hideCluster(id: peer.id, text: peer.text)
        vm.refreshHiddenContent()
        XCTAssertEqual(vm.visibleClusters, [mine])
        XCTAssertFalse(vm.hasLiveAnswerCloud(excluding: vm.hiddenClusterIDs))
        hiddenStore.unhideCluster(id: peer.id)
        vm.refreshHiddenContent()
        XCTAssertEqual(vm.visibleClusters, [mine, peer])
        XCTAssertEqual(vm.selfSubmissionId, "s-1")
        XCTAssertEqual(api.todayCallCount, 1)
        XCTAssertEqual(api.voteQuestions.count, 1)
    }

    func testForegroundChangesCountdownKeyWhenSameRevealGainsACluster() async {
        api.yesterdayResult = .success(answeredYesterday)
        let vm = makeVM()
        await vm.boot().value
        let previous = vm.yesterday?.revealPresentationID
        let runnerUp = YesterdayCluster(id: "runner", canonicalText: "jam", submissionCount: 1,
                                        finalRank: 2, finalPctOfTotal: 0.2)
        api.yesterdayResult = .success(Yesterday(id: answeredYesterday.id, text: answeredYesterday.text,
                                                 topClusters: [winner, runnerUp], selfClusterId: winner.id))
        await vm.refreshOnForeground()
        XCTAssertNotEqual(previous, vm.yesterday?.revealPresentationID)
        XCTAssertEqual(vm.yesterday?.revealPresentationID, [answeredYesterday.id, winner.id, runnerUp.id])
        await vm.revealComplete().value
        XCTAssertNotNil(vm.question)
    }

    func testUTF16LimitRejects141EmojiAndAllows140() async {
        let vm = makeVM()
        await vm.boot().value
        let fits = String(repeating: "🙂", count: 140)
        let tooLong = fits + "🙂"
        XCTAssertNil(AnswerLength.message(for: fits))
        XCTAssertTrue(AnswerLength.message(for: tooLong)?.contains("282/280") == true)
        await vm.submit(answer: tooLong)
        XCTAssertTrue(api.submitRequests.isEmpty)
        await vm.submit(answer: fits)
        XCTAssertEqual(api.submitRequests.map(\.rawText), [fits])
    }

    func testBootWithNoYesterdayLoadsQuestion() async {
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
        XCTAssertFalse(vm.exploringPast)
        // deviceToken threaded into fetchYesterday
        XCTAssertEqual(api.yesterdayTokens, ["TEST-IFV"])
    }

    func testBootWithUnseenAnsweredYesterdayShowsReveal() async {
        api.yesterdayResult = .success(answeredYesterday)
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .reveal(answeredYesterday))
        // Reveal short-circuits — today's question is NOT fetched yet.
        XCTAssertEqual(api.todayCallCount, 0)
    }

    func testInvalidClustersNeverEnterReveal() async {
        let empty = YesterdayCluster(id: "empty", canonicalText: "gone", submissionCount: 0,
                                     finalRank: 2, finalPctOfTotal: 0)
        let demo = YesterdayCluster(id: DEMO_CLUSTERS[0].id, canonicalText: "demo", submissionCount: 3,
                                    finalRank: 3, finalPctOfTotal: 0)
        api.yesterdayResult = .success(Yesterday(id: answeredYesterday.id, text: answeredYesterday.text,
                                                 topClusters: [empty, demo, winner], selfClusterId: winner.id))
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .reveal(answeredYesterday))
    }

    func testExpiredSessionSurfacesSignInErrorAndRetryClearsIt() async {
        api.yesterdayResult = .failure(APIError.http(401))
        let vm = makeVM(identity: { "one" })
        await vm.boot().value
        XCTAssertEqual(vm.phase, .error)
        XCTAssertEqual(vm.errorMsg, HomeViewModel.signInError)
        XCTAssertEqual(vm.displayError, HomeViewModel.signInMessage)
        XCTAssertEqual(api.todayCallCount, 0)
        api.yesterdayResult = .success(nil)
        await vm.retry().value
        XCTAssertNil(vm.errorMsg)
        XCTAssertNotNil(vm.question)
    }

    func testSeenRevealIsScopedToAccountAndSignOutClearsPrivateStateImmediately() async {
        var user: String? = "one"
        api.yesterdayResult = .success(answeredYesterday)
        let vm = makeVM(identity: { user })
        await vm.boot().value
        await vm.revealComplete().value
        await vm.submit(answer: "personal")
        user = "two"
        vm.accountDidChange()
        XCTAssertNil(vm.selfSubmissionId)
        XCTAssertNil(vm.submitResponse)
        XCTAssertNil(vm.yesterday)
        XCTAssertTrue(vm.text.isEmpty)
        let revealed = await waitUntil { vm.phase == .reveal(answeredYesterday) }
        XCTAssertTrue(revealed)
        user = nil
        api.yesterdayResult = .success(nil)
        vm.accountDidChange()
        XCTAssertNil(vm.yesterday)
        let guest = await waitUntil { vm.question != nil }
        XCTAssertTrue(guest)
    }

    func testBootWithSeenYesterdayLoadsQuestion() async {
        api.yesterdayResult = .success(answeredYesterday)
        revealStoreBacking.preload("reveal_seen_y-1", "1")
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
    }

    func testBootWithUnansweredYesterdaySkipsReveal() async {
        // §2.2: reveal needs self_cluster_id non-null — user never answered it.
        api.yesterdayResult = .success(unansweredYesterday)
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
    }

    func testYesterdayFetchErrorIsSwallowedAndFallsThroughToQuestion() async {
        // §2.2: any error in the yesterday step is swallowed (RN try/catch).
        api.yesterdayResult = .failure(APIError.http(500))
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
        XCTAssertNil(vm.errorMsg)
    }

    // MARK: loadQuestion 404 → archive fallback (§2.3, App-Review-critical)

    func testTodayFourOhFourSubstitutesNewestArchiveTile() async {
        api.todayResult = .failure(APIError.http(404))
        api.archiveResult = .success(ArchivePage(tiles: [archiveTile], nextCursor: nil))
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-archived", text: "AN OLDER QUESTION")))
        XCTAssertTrue(vm.exploringPast)
        XCTAssertEqual(api.archiveCallCount, 1)
    }

    func testTodayFourOhFourWithEmptyArchiveShowsNoDrop() async {
        api.todayResult = .failure(APIError.http(404))
        api.archiveResult = .success(ArchivePage(tiles: [], nextCursor: nil))
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .noDrop)
    }

    func testTodayFourOhFourWithArchiveErrorShowsNoDrop() async {
        // RN parity (§2.3 verbatim): fetchArchive().catch(() => setPhase("no_drop")).
        api.todayResult = .failure(APIError.http(404))
        api.archiveResult = .failure(APIError.http(500))
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .noDrop)
    }

    func testTodayNonFourOhFourErrorShowsErrorPhaseWithMessage() async {
        api.todayResult = .failure(APIError.http(500))
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .error)
        // Keep the diagnostic for the state machine, off the localized retry card.
        XCTAssertEqual(vm.errorMsg, "fetchTodayQuestion: 500")
        XCTAssertNil(vm.displayError)
    }

    // MARK: Watchdog (the 2.1(a) fix)

    func testProductionWatchdogDefaultIsTwelveSeconds() {
        XCTAssertEqual(HomeViewModel.defaultWatchdogInterval, 12)
        XCTAssertEqual(makeVM().watchdogInterval, 12)
    }

    func testStalledBootForcesErrorWithinWatchdogDeadline() async {
        api.stallToday = true
        let vm = makeVM(watchdogInterval: 0.5)
        vm.boot()
        let reachedError = await waitUntil(timeout: 2) { vm.phase == .error }
        XCTAssertTrue(reachedError, "watchdog must force .error while boot is stalled")
    }

    func testWatchdogNeverOverwritesResolvedPhase() async {
        let vm = makeVM(watchdogInterval: 0.3)
        await vm.boot().value
        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
        // Let the (cancelled) watchdog deadline pass — phase must not flip.
        try? await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
    }

    // MARK: Retry

    func testRetryAfterErrorLoadsQuestion() async {
        api.todayResult = .failure(APIError.http(500))
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .error)

        api.todayResult = .success(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?"))
        await vm.retry().value
        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
        XCTAssertNil(vm.errorMsg)
    }

    func testRetryAfterStalledWatchdogErrorRecovers() async {
        // The stalled first fetch never returns; retry must not be blocked by
        // the stale in-flight guard, and the stale attempt must not overwrite
        // the new phase later.
        api.stallToday = true
        let vm = makeVM(watchdogInterval: 0.3)
        vm.boot()
        let reachedError = await waitUntil(timeout: 2) { vm.phase == .error }
        XCTAssertTrue(reachedError)

        api.stallToday = false
        await vm.retry().value
        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
    }

    // MARK: Submit (§2.7)

    func testSubmitSendsUntrimmedTextWithDwellAndEntersWordcloud() async {
        let vm = makeVM()
        await vm.boot().value

        await vm.submit(answer: "  spicy take  ")

        XCTAssertEqual(vm.phase, .wordcloud(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
        XCTAssertEqual(api.submitRequests.count, 1)
        let request = api.submitRequests[0]
        XCTAssertEqual(request.rawText, "  spicy take  ", "raw_text is sent UNTRIMMED")
        XCTAssertEqual(request.questionId, "q-today")
        XCTAssertEqual(request.deviceToken, "TEST-IFV")
        XCTAssertNotNil(request.submissionNonce)
        XCTAssertGreaterThanOrEqual(request.dwellMs, 0)
        XCTAssertLessThan(request.dwellMs, 10_000)
        // SubmitResponse retained for Task 10 (wordcloud).
        XCTAssertEqual(vm.selfClusterId, "c-1")
        XCTAssertEqual(vm.selfSubmissionId, "s-1")
    }

    func testTransportRetryKeepsNonceUntilDeleteAndSuccessfulRetryClearsError() async throws {
        let vm = makeVM()
        await vm.boot().value
        let success = api.submitResult
        api.submitResult = .failure(URLError(.timedOut))
        await vm.submit(answer: "toast")
        XCTAssertNotNil(vm.errorMsg)
        let nonce = try XCTUnwrap(api.submitRequests.last?.submissionNonce)
        api.submitResult = success
        await vm.submit(answer: "toast")
        XCTAssertEqual(api.submitRequests.last?.submissionNonce, nonce)
        XCTAssertNil(vm.errorMsg)
        vm.answerDeleted()
        await vm.submit(answer: "toast")
        XCTAssertNotEqual(try XCTUnwrap(api.submitRequests.last?.submissionNonce), nonce)
    }

    func testAnswerDeviceAndQuestionEachRenewPendingNonce() async {
        let vm = makeVM()
        await vm.boot().value
        api.submitResult = .failure(URLError(.networkConnectionLost))
        await vm.submit(answer: "toast")
        await vm.submit(answer: "jam")
        deviceStoreBacking.preload(DeviceTokenProvider.key, "replacement")
        await vm.submit(answer: "jam")
        api.todayResult = .success(TodayQuestion(id: "next", text: "Next"))
        await vm.refreshOnForeground()
        let changed = await waitUntil { vm.question?.id == "next" }
        XCTAssertTrue(changed)
        await vm.submit(answer: "jam")
        XCTAssertEqual(Set(api.submitRequests.compactMap(\.submissionNonce)).count, 4)
    }

    func testSecondTapAndForegroundCannotInterruptPendingVote() async {
        let vm = makeVM()
        await vm.boot().value
        api.beforeSubmitReturns = { [weak api] in
            api?.beforeSubmitReturns = nil
            XCTAssertTrue(vm.isSubmitting)
            await vm.submit(answer: "second")
            await vm.refreshOnForeground()
        }
        await vm.submit(answer: "first")
        XCTAssertFalse(vm.isSubmitting)
        XCTAssertEqual(api.submitRequests.map(\.rawText), ["first"])
        XCTAssertEqual(api.todayCallCount, 1)
        await vm.submit(answer: "after success")
        XCTAssertEqual(api.submitRequests.count, 1)
    }

    func testVoteThatCompletesAfterAccountSwitchCannotRestoreAnotherUsersAnswer() async {
        var user = "one"
        let vm = makeVM(identity: { user })
        await vm.boot().value
        api.beforeSubmitReturns = { [weak api] in
            api?.beforeSubmitReturns = nil
            user = "two"
            vm.accountDidChange()
        }
        await vm.submit(answer: "private")
        let ready = await waitUntil { vm.question != nil }
        XCTAssertTrue(ready)
        XCTAssertTrue(vm.text.isEmpty)
        XCTAssertNil(vm.selfSubmissionId)
        XCTAssertNil(vm.submitResponse)
        XCTAssertFalse(vm.isSubmitting)
    }

    func testForegroundPreservesSameQuestionDraftAndVoteButResetsOnNextDrop() async {
        let vm = makeVM()
        await vm.boot().value
        vm.text = "draft"
        let rendered = vm.renderedAt
        await vm.refreshOnForeground()
        XCTAssertEqual(vm.text, "draft")
        XCTAssertEqual(vm.renderedAt, rendered)
        await vm.submit(answer: "draft")
        api.voteResult = .success(CurrentVote(submissionId: "s-1", clusterId: "c-1"))
        await vm.refreshOnForeground()
        XCTAssertEqual(vm.selfSubmissionId, "s-1")
        api.yesterdayResult = .success(answeredYesterday)
        api.todayResult = .success(TodayQuestion(id: "new", text: "New question"))
        await vm.refreshOnForeground()
        let revealing = await waitUntil { vm.phase == .reveal(answeredYesterday) }
        XCTAssertTrue(revealing)
        XCTAssertTrue(vm.text.isEmpty)
        XCTAssertNil(vm.submitResponse)
        XCTAssertNil(vm.selfClusterId)
        XCTAssertNil(vm.selfSubmissionId)
        await vm.revealComplete().value
        XCTAssertEqual(vm.question?.id, "new")
    }

    func testInterruptedForegroundCheckLeavesTheCloudUntilTheNextCheck() async {
        let vm = makeVM()
        await vm.boot().value
        await vm.submit(answer: "draft")
        api.todayResult = .success(TodayQuestion(id: "new", text: "Next"))
        // SwiftUI cancels the foreground check when a sheet opens.
        api.onFetchToday = { withUnsafeCurrentTask { $0?.cancel() } }
        let check = Task { await vm.refreshOnForeground() }
        await check.value
        XCTAssertEqual(vm.selfSubmissionId, "s-1")
        api.onFetchToday = nil
        await vm.refreshOnForeground()
        let ready = await waitUntil { vm.question?.id == "new" }
        XCTAssertTrue(ready)
        XCTAssertNil(vm.selfSubmissionId)
    }

    func testSameRevealStaysVisibleAcrossForegroundCheck() async {
        api.yesterdayResult = .success(answeredYesterday)
        let vm = makeVM()
        await vm.boot().value
        await vm.refreshOnForeground()
        XCTAssertEqual(vm.phase, .reveal(answeredYesterday))
        XCTAssertEqual(api.todayCallCount, 0)
    }

    func testClosedDuringSubmitRechecksTodayAndDropsOldDraft() async {
        let vm = makeVM()
        await vm.boot().value
        api.submitResult = .failure(APIError.server("question closed"))
        api.todayResult = .failure(APIError.http(404))
        await vm.submit(answer: "too late")
        let closed = await waitUntil { vm.phase == .noDrop }
        XCTAssertTrue(closed)
        XCTAssertNil(vm.question)
        XCTAssertEqual(vm.text, "")
    }

    func testCloudNeedsSuccessAndOneVisibleLivePeer() async {
        let vm = makeVM(clusters: [
            WordcloudCluster(id: "c-1", text: "mine", count: 1),
            WordcloudCluster(id: "peer", text: "another", count: 1),
            WordcloudCluster(id: "withdrawn", text: "gone", count: 0),
            WordcloudCluster(id: "negative", text: "gone", count: -1),
            WordcloudCluster(id: DEMO_CLUSTERS[0].id, text: "example", count: 1)
        ])
        await vm.boot().value
        let delivered = await waitUntil { vm.clusters.count == 2 }
        XCTAssertTrue(delivered)
        XCTAssertEqual(vm.liveCount, 2)
        XCTAssertFalse(vm.hasLiveAnswerCloud(excluding: []))
        await vm.submit(answer: "disagree")
        XCTAssertTrue(vm.hasLiveAnswerCloud(excluding: []))
        XCTAssertFalse(vm.hasLiveAnswerCloud(excluding: ["peer"]))
        XCTAssertFalse(vm.hasLiveAnswerCloud(excluding: ["c-1"]))
        vm.answerDeleted()
        XCTAssertFalse(vm.hasLiveAnswerCloud(excluding: []))
    }

    func testArchiveSubstituteCannotEarnAnAnswerCompletion() async {
        api.todayResult = .failure(APIError.http(404))
        api.archiveResult = .success(ArchivePage(tiles: [archiveTile], nextCursor: nil))
        let vm = makeVM(clusters: [WordcloudCluster(id: "peer", text: "another", count: 1)])
        await vm.boot().value
        let delivered = await waitUntil { !vm.clusters.isEmpty }
        XCTAssertTrue(delivered)
        await vm.submit(answer: "agree")
        XCTAssertTrue(api.submitRequests.isEmpty)
        vm.explorePast()
        guard case .wordcloud = vm.phase else { return XCTFail("Read-only archive unavailable") }
        XCTAssertFalse(vm.hasLiveAnswerCloud(excluding: []))
    }

    func testZeroCountReceiptDoesNotQualifyForReview() async {
        api.submitResult = .success(SubmitResponse(
            clusterId: "mine", submissionCount: 0, normalizedText: "mine", submissionId: "s"
        ))
        let vm = makeVM(clusters: [WordcloudCluster(id: "peer", text: "another", count: 1)])
        await vm.boot().value
        await vm.submit(answer: "mine")
        XCTAssertNil(vm.submitResponse)
        XCTAssertNotNil(vm.errorMsg)
        XCTAssertFalse(vm.hasLiveAnswerCloud(excluding: []))
    }

    func testWithdrawnOwnClusterAndVisiblePeerCannotTriggerReview() async {
        let vm = makeVM(clusters: [
            WordcloudCluster(id: "c-1", text: "withdrawn", count: 0),
            WordcloudCluster(id: "peer", text: "peer", count: 2)
        ])
        await vm.boot().value
        let delivered = await waitUntil { vm.liveCount == 2 }
        XCTAssertTrue(delivered)
        await vm.submit(answer: "withdrawn")
        XCTAssertFalse(vm.hasLiveAnswerCloud(excluding: []))
    }

    func testSubmitFailureStaysInQuestionAndDoesNotShowServerDiagnostics() async {
        api.submitResult = .failure(APIError.server("too spicy"))
        let vm = makeVM()
        await vm.boot().value

        await vm.submit(answer: "x")
        XCTAssertFalse(vm.hasLiveAnswerCloud(excluding: []))

        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
        XCTAssertEqual(vm.errorMsg, "too spicy")
        XCTAssertEqual(vm.displayError, String(localized: "Couldn't confirm your vote. Try again."))
    }

    func testModerationFailureKeepsTheOriginalAnswerAndLocalizesOnlyTheMessage() async {
        let reason = "that won't fly. try again."
        let answer = "  50% %@ 🌮  "
        api.submitResult = .failure(APIError.server(reason))
        let vm = makeVM()
        await vm.boot().value
        await vm.submit(answer: answer)
        XCTAssertEqual(api.submitRequests.last?.rawText, answer)
        XCTAssertEqual(vm.text, answer)
        XCTAssertEqual(vm.errorMsg, reason)
        XCTAssertEqual(vm.displayError, String(localized: "That answer doesn’t follow the rules. Try another one."))
    }

    // MARK: Reveal completion ordering (§2.6 — App-Review-relevant)

    func testRevealCompleteMarksSeenBeforeHookThenLoadsQuestion() async {
        api.yesterdayResult = .success(answeredYesterday)
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.phase, .reveal(answeredYesterday))

        var order: [String] = []
        var seenFlagAtHookTime: String?
        vm.setRevealAdEligibility(true)
        vm.postRevealHook = { [revealStoreBacking] _, allowed in
            XCTAssertTrue(allowed())
            order.append("hook")
            seenFlagAtHookTime = revealStoreBacking?.storage["reveal_seen_y-1"]
            return true
        }
        api.onFetchToday = { order.append("fetchToday") }

        let first = vm.revealComplete()
        let duplicate = vm.revealComplete()
        await first.value
        await duplicate.value
        XCTAssertFalse(vm.isFinishingReveal)
        XCTAssertEqual(order, ["hook", "fetchToday"])
        XCTAssertEqual(seenFlagAtHookTime, "1", "markRevealSeen must run BEFORE the ad hook")
        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
    }

    func testLeavingTodayWhileLoadingAdvancesImmediatelyAndCannotPresentOnReturn() async {
        api.yesterdayResult = .success(answeredYesterday)
        let vm = makeVM()
        await vm.boot().value
        var parked: CheckedContinuation<Void, Never>?
        vm.setRevealAdEligibility(true)
        vm.postRevealHook = { _, allowed in
            XCTAssertTrue(allowed())
            await withCheckedContinuation { parked = $0 }
            XCTAssertFalse(allowed())
            return true // A loader may ignore cancellation and deliver a late callback.
        }
        let pending = vm.revealComplete()
        let started = await waitUntil { parked != nil }
        XCTAssertTrue(started)
        vm.setRevealAdEligibility(false)
        vm.setRevealAdEligibility(true)
        let advanced = await waitUntil { self.api.todayCallCount == 1 }
        XCTAssertTrue(advanced)
        parked?.resume()
        await pending.value
        XCTAssertFalse(vm.isFinishingReveal)
        XCTAssertFalse(vm.attemptedInterstitial)
        XCTAssertEqual(api.todayCallCount, 1)
        XCTAssertEqual(revealStoreBacking.storage["reveal_seen_y-1"], "1")
    }

    func testAccountChangeAbandonsOldRevealEvenAfterAdLoadFinishes() async {
        var owner: String? = "first"
        api.yesterdayResult = .success(answeredYesterday)
        let vm = makeVM(identity: { owner })
        await vm.boot().value
        vm.setRevealAdEligibility(true)
        vm.postRevealHook = { _, allowed in
            owner = "second"
            XCTAssertFalse(allowed())
            self.api.yesterdayResult = .success(nil)
            vm.accountDidChange()
            return true
        }
        await vm.revealComplete().value
        vm.postRevealHook = nil
        let advanced = await waitUntil { self.api.todayCallCount == 1 }
        XCTAssertTrue(advanced)
        XCTAssertEqual(vm.voteOwner.userID, "second")
        XCTAssertFalse(vm.attemptedInterstitial)
        XCTAssertFalse(vm.isFinishingReveal)
    }

    func testRevealWithoutPresentationPermissionSkipsTheLoad() async {
        api.yesterdayResult = .success(answeredYesterday)
        let vm = makeVM()
        await vm.boot().value
        vm.postRevealHook = { _, _ in XCTFail("Loaded without presentation permission"); return true }
        await vm.revealComplete().value
        XCTAssertEqual(api.todayCallCount, 1)
        XCTAssertFalse(vm.attemptedInterstitial)
    }

    // MARK: Live counter (§2.5 / §10)

    func testLiveCountIsSumOfAllClusterCounts() async {
        let vm = makeVM(clusters: [
            WordcloudCluster(id: "a", text: "tacos", count: 3),
            WordcloudCluster(id: "b", text: "pizza", count: 2),
        ])
        await vm.boot().value
        let delivered = await waitUntil { vm.liveCount == 5 }
        XCTAssertTrue(delivered, "liveCount must be Σ submission_count over the snapshot")
    }

    // MARK: Delete-own-answer reset (§2.8)

    func testAnswerDeletedResetsToQuestionPhase() async {
        let vm = makeVM()
        await vm.boot().value
        await vm.submit(answer: "mine")
        guard case .wordcloud = vm.phase else {
            return XCTFail("expected wordcloud after submit")
        }
        let renderedBefore = vm.renderedAt

        try? await Task.sleep(nanoseconds: 20_000_000)
        vm.answerDeleted()

        XCTAssertEqual(vm.phase, .question(TodayQuestion(id: "q-today", text: "WOULD YOU RATHER?")))
        XCTAssertEqual(vm.text, "")
        XCTAssertNil(vm.selfClusterId)
        XCTAssertNil(vm.selfSubmissionId)
        XCTAssertGreaterThan(vm.renderedAt, renderedBefore, "dwell timer must restart")
    }
}

// MARK: - Component logic vectors (§10)

final class WordcloudReviewStateTests: XCTestCase {
    func testNeedsPriorViewAndExplicitReturnOnce() {
        var state = WordcloudReviewState.waiting
        XCTAssertNil(state.observe(.otherTab, afterAd: false))
        XCTAssertNil(state.observe(.visible, afterAd: false))
        XCTAssertNil(state.observe(.visible, afterAd: false))
        XCTAssertNil(state.observe(.otherTab, afterAd: false))
        XCTAssertEqual(state.observe(.visible, afterAd: false), .requestIfEligible)
        XCTAssertNil(state.observe(.otherTab, afterAd: false))
        XCTAssertNil(state.observe(.visible, afterAd: false))
    }

    func testInterruptionOrLostCloudInvalidatesReturn() {
        for interruption in [WordcloudReviewState.Context.interrupted, .waiting] {
            var state = WordcloudReviewState.waiting
            XCTAssertNil(state.observe(.visible, afterAd: false))
            XCTAssertNil(state.observe(.otherTab, afterAd: false))
            XCTAssertNil(state.observe(interruption, afterAd: false))
            XCTAssertNil(state.observe(.visible, afterAd: false))
        }
    }

    func testLateSiblingPresentationCancelsQueuedReturnEvenIfAnotherTabIsClear() {
        var state = WordcloudReviewState.waiting
        XCTAssertNil(state.observe(.visible, afterAd: false))
        XCTAssertNil(state.observe(.otherTab, afterAd: false))
        XCTAssertEqual(state.observe(.visible, afterAd: false), .requestIfEligible)
        var busy = TabPresentationBusy.defaultValue
        TabPresentationBusy.reduce(value: &busy) { true }
        TabPresentationBusy.reduce(value: &busy) { false }
        var pending = true
        XCTAssertNil(state.observe(busy ? .interrupted : .visible, afterAd: false) { pending = false })
        XCTAssertFalse(pending)
        XCTAssertNil(state.observe(.visible, afterAd: false))
    }

    func testAdSessionCountsOnceAndNeverRequests() {
        var state = WordcloudReviewState.waiting
        XCTAssertNil(state.observe(.otherTab, afterAd: true))
        XCTAssertEqual(state.observe(.visible, afterAd: true), .countOnly)
        XCTAssertNil(state.observe(.otherTab, afterAd: true))
        XCTAssertNil(state.observe(.visible, afterAd: true))
    }
}

final class LiveCounterFormatTests: XCTestCase {

    func testLabelUsesEnLocaleGrouping() {
        XCTAssertEqual(LiveCounter.label(for: 1234), "1,234 VOTES AND COUNTING")
    }

    func testIncompleteCountsStayHonest() {
        XCTAssertEqual(LiveCounter.label(for: 0), "VOTING IS OPEN")
        XCTAssertEqual(LiveCounter.label(for: 1), "1 VOTE AND COUNTING")
        XCTAssertEqual(LiveCounter.label(for: 1234, lowerBound: true), "1,234+ VOTES AND COUNTING")
        XCTAssertEqual(LiveCounter.voteLabel(for: 100, lowerBound: true), "100+ VOTES")
    }
}

final class SubmitButtonGateTests: XCTestCase {

    func testMinDwellIsThreeSeconds() {
        XCTAssertEqual(SubmitButton.minDwellMs, 3000)
    }

    func testDwellBoundaryIsInclusive() {
        // §10: gate uses elapsed >= 3000 — 3000 ms exactly ⇒ met.
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(SubmitButton.dwellSatisfied(startedAt: start, now: start.addingTimeInterval(3.0)))
        XCTAssertFalse(SubmitButton.dwellSatisfied(startedAt: start, now: start.addingTimeInterval(2.999)))
    }

    func testEnabledRequiresDwellAndText() {
        // §10 vectors 1–3.
        XCTAssertFalse(SubmitButton.isEnabled(dwellMet: false, hasText: true))
        XCTAssertFalse(SubmitButton.isEnabled(dwellMet: true, hasText: false))
        XCTAssertTrue(SubmitButton.isEnabled(dwellMet: true, hasText: true))
    }
}
