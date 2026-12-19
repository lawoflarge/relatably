import XCTest
@testable import Relatably

@MainActor
private final class MockBoardAPI: BoardAPI {
    var profile = AuthMeResponse(uid: "me", handle: "Player 019ABC", isPublic: true, locale: "en", shadowbanned: false)
    var profileError: Error?
    var requestError: Error?
    var requestResult = FriendMutationResponse(id: "pair", status: "pending")
    var onRequest: (() async -> Void)?
    private(set) var targets: [String] = []
    var entries: [LeaderboardEntry] = []
    var partial: Bool?
    var fetchError: Error?
    var onFetch: (() async -> Void)?
    private(set) var calls: [(period: LeaderboardPeriod, scope: LeaderboardScope, limit: Int?)] = []
    var blockError: Error?
    var reportError: Error?
    private(set) var blockedUserIds: [String] = []
    private(set) var reportPayloads: [ReportPayload] = []

    func fetchAuthMe() async throws -> AuthMeResponse {
        if let profileError { throw profileError }
        return profile
    }

    func requestFriend(targetUserId: String) async throws -> FriendMutationResponse {
        targets.append(targetUserId)
        let hook = onRequest
        onRequest = nil
        await hook?()
        if let requestError { throw requestError }
        return requestResult
    }

    func fetchLeaderboard(
        period: LeaderboardPeriod,
        scope: LeaderboardScope,
        limit: Int?
    ) async throws -> LeaderboardResponse {
        calls.append((period, scope, limit))
        let result = LeaderboardResponse(entries: entries, partial: partial)
        let hook = onFetch
        onFetch = nil
        await hook?()
        if let fetchError { throw fetchError }
        return result
    }

    func blockUser(targetUserId: String) async throws {
        blockedUserIds.append(targetUserId)
        if let blockError { throw blockError }
    }

    func reportContent(_ payload: ReportPayload) async throws {
        reportPayloads.append(payload)
        if let reportError { throw reportError }
    }
}

final class MockBoardStore: BoardModerationStoring {
    var blockedIds: Set<String> = []
    var addError: Error?
    private(set) var added: [(userId: String, handle: String?, owner: String?)] = []
    private(set) var confirmed: [(userId: String, owner: String)] = []

    func blockedUserIds(owner: String?) -> Set<String> {
        blockedIds.union(added.filter { $0.owner == nil || $0.owner == owner }.map { $0.userId })
    }

    func addBlockedUser(userId: String, handle: String?, owner: String?) throws {
        if let addError { throw addError }
        added.append((userId, handle, owner))
    }

    func confirmBlock(userId: String, owner: String) {
        confirmed.append((userId, owner))
    }
}

private func entry(
    _ id: String,
    handle: String? = nil,
    score: Int = 100,
    rank: Int? = nil
) -> LeaderboardEntry {
    LeaderboardEntry(userId: id, handle: handle, score: score, dailyRank: rank, locale: "en")
}

@MainActor
final class BoardViewModelTests: XCTestCase {
    private func makeVM(_ api: MockBoardAPI, store: MockBoardStore = MockBoardStore()) -> BoardViewModel {
        BoardViewModel(
            api: { _ in api },
            store: store,
            deviceTokenProvider: DeviceTokenProvider(
                store: InMemoryStringStore(),
                makeToken: { "TEST-IFV" }
            )
        )
    }

    func testBootFetchesDailyGlobalWithoutLimitOnlyOnceWhenActive() async {
        let api = MockBoardAPI()
        let vm = makeVM(api)
        await vm.update(userID: nil, active: false).value
        XCTAssertTrue(api.calls.isEmpty)
        await vm.update(userID: nil, active: true).value
        await vm.update(userID: nil, active: true).value
        await vm.setPeriod(.daily).value
        await vm.setPeriod(.weekly).value
        await vm.setScope(.friends).value
        XCTAssertEqual(api.calls.count, 1)
        XCTAssertEqual(api.calls.first?.period, .daily)
        XCTAssertEqual(api.calls.first?.scope, .global)
        XCTAssertNil(api.calls.first?.limit)
        XCTAssertFalse(vm.loading)
        XCTAssertFalse(vm.loadFailed)
        XCTAssertTrue(vm.rows.isEmpty)
    }

    func testGlobalAndFriendsNeverShowDemoResponsesOrTreatErrorsAsEmptySuccess() async {
        let api = MockBoardAPI()
        let vm = makeVM(api)
        api.entries = [entry("demo-maya", rank: 1), entry("DEMO-bob"), entry(""), entry(" ")]
        await vm.update(userID: "me", active: true).value
        for scope in [LeaderboardScope.global, .friends] {
            await vm.setScope(scope).value
            XCTAssertFalse(vm.loadFailed)
            XCTAssertTrue(vm.rows.isEmpty)
            api.fetchError = APIError.http(500)
            await vm.reload().value
            XCTAssertTrue(vm.loadFailed)
            XCTAssertFalse(vm.loading)
            XCTAssertTrue(vm.rows.isEmpty)
            api.fetchError = nil
            let demo = api.entries
            api.entries = [entry("real")]
            await vm.reload().value
            XCTAssertFalse(vm.loadFailed)
            XCTAssertEqual(vm.rows.map(\.id), ["real"])
            api.entries = demo
        }
    }

    func testFilteringPreservesScoresAndGlobalRanksWithoutPromotingAnotherPlayer() async {
        let api = MockBoardAPI()
        let store = MockBoardStore()
        store.blockedIds = ["hidden"]
        api.entries = [
            entry("hidden", rank: 1), entry("demo-maya", rank: 1), entry("a", score: 17, rank: 3),
            entry("a", score: 10, rank: 4), entry("b", score: 9), entry("c", score: 4, rank: 0),
        ]
        let vm = makeVM(api, store: store)
        await vm.update(userID: "me", active: true).value
        XCTAssertEqual(vm.rows.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(vm.rows.map(\.rank), [3, nil, nil])
        await vm.setScope(.friends).value
        XCTAssertEqual(vm.rows.first?.rank, 3)
        await vm.setPeriod(.alltime).value
        XCTAssertEqual(api.calls.last?.period, .alltime)
        XCTAssertEqual(vm.rows.map(\.entry.score), [17, 9, 4])
        XCTAssertTrue(vm.rows.allSatisfy { $0.rank == nil })
    }

    func testPartialScoreLabelFollowsScopeWithoutRenumberingScores() async {
        let api = MockBoardAPI()
        let vm = makeVM(api)
        api.entries = [entry("player", rank: 29)]
        api.partial = true
        await vm.update(userID: "me", active: true).value
        XCTAssertEqual(vm.scopeNotice, "Showing a limited set of public scores")
        await vm.setScope(.friends).value
        XCTAssertEqual(vm.scopeNotice, "Scores from a selection of friends")
        XCTAssertEqual(vm.rows.first?.rank, 29)
        api.partial = nil
        await vm.reload().value
        XCTAssertNil(vm.scopeNotice)
        api.partial = true
        api.entries = []
        await vm.reload().value
        XCTAssertEqual(vm.emptyLabel, "No public scores in this selection.")
        await vm.update(userID: nil, active: true).value
        XCTAssertEqual(vm.scope, .global)
        XCTAssertEqual(vm.emptyLabel, "No public scores in this selection.")
    }

    func testSupersededFetchCannotOverwriteCurrentPeriod() async {
        let api = MockBoardAPI()
        let vm = makeVM(api)
        api.entries = [entry("stale")]
        api.onFetch = {
            api.entries = [entry("fresh")]
            await vm.setPeriod(.alltime).value
        }
        await vm.update(userID: nil, active: true).value
        XCTAssertEqual(vm.rows.map(\.id), ["fresh"])
        XCTAssertFalse(vm.loading)
    }

    func testSwitchAccountInvalidatesPrivateFetchAndClearsModerationTarget() async throws {
        let api = MockBoardAPI()
        let vm = makeVM(api)
        await vm.update(userID: "first", active: true).value
        api.entries = [entry("private")]
        api.onFetch = {
            api.entries = [entry("public")]
            await vm.update(userID: "second", active: true).value
        }
        await vm.setScope(.friends).value
        XCTAssertEqual(vm.scope, .global)
        XCTAssertEqual(vm.rows.map(\.id), ["public"])
        let row = try XCTUnwrap(vm.rows.first)
        vm.openSheet(row)
        XCTAssertEqual(vm.sheetTarget, row)
        await vm.update(userID: nil, active: true).value
        XCTAssertNil(vm.sheetTarget)
        await vm.blockUser(row)
        await vm.reportUser(row)
        XCTAssertTrue(api.blockedUserIds.isEmpty)
        XCTAssertTrue(api.reportPayloads.isEmpty)
        await vm.setScope(.friends).value
        XCTAssertEqual(vm.scope, .global)
    }

    func testSelfCannotBeModeratedAndTabReloadHonorsBlocksFromFriends() async throws {
        let api = MockBoardAPI()
        let store = MockBoardStore()
        let vm = makeVM(api, store: store)
        api.entries = [entry("me"), entry("other")]
        await vm.update(userID: "me", active: true).value
        vm.openSheet(try XCTUnwrap(vm.rows.first))
        XCTAssertNil(vm.sheetTarget)
        await vm.update(userID: "me", active: false).value
        XCTAssertTrue(vm.rows.isEmpty)
        store.blockedIds = ["other"]
        await vm.update(userID: "me", active: true).value
        XCTAssertEqual(vm.rows.map(\.id), ["me"])
    }

    func testGuestBlocksLocallyAndAccountSyncFailureKeepsTheBlock() async throws {
        for owner in [nil, "me"] as [String?] {
            let api = MockBoardAPI()
            let store = MockBoardStore()
            let vm = makeVM(api, store: store)
            api.blockError = APIError.http(500)
            api.entries = [entry("other", handle: "player")]
            await vm.update(userID: owner, active: true).value
            let row = try XCTUnwrap(vm.rows.first)
            vm.openSheet(row)
            await vm.blockUser(row)
            XCTAssertEqual(store.blockedUserIds(owner: owner), ["other"])
            XCTAssertEqual(store.blockedUserIds(owner: "unrelated").contains("other"), owner == nil)
            XCTAssertEqual(store.added.first?.handle, "player")
            XCTAssertTrue(store.confirmed.isEmpty)
            XCTAssertEqual(api.blockedUserIds, owner == nil ? [] : ["other"])
            XCTAssertTrue(vm.rows.isEmpty)
            XCTAssertEqual(vm.alert?.title, "Blocked on this device")
            await vm.reload().value
            XCTAssertTrue(vm.rows.isEmpty)
        }
    }

    func testSwitchingAccountsDropsAPreviousPlayersBlockList() async throws {
        let api = MockBoardAPI()
        let store = MockBoardStore()
        let vm = makeVM(api, store: store)
        api.entries = [entry("other")]
        await vm.update(userID: "one", active: true).value
        let row = try XCTUnwrap(vm.rows.first)
        vm.openSheet(row)
        await vm.blockUser(row)
        await vm.reload().value
        XCTAssertEqual(store.confirmed.first?.owner, "one")
        XCTAssertEqual(store.confirmed.first?.userId, "other")
        XCTAssertTrue(vm.rows.isEmpty)
        await vm.update(userID: "two", active: true).value
        XCTAssertEqual(vm.rows, [row])
        XCTAssertNil(vm.alert)
    }

    func testLocalBlockFailureDoesNotClaimSuccess() async throws {
        let api = MockBoardAPI()
        let store = MockBoardStore()
        store.addError = APIError.invalidResponse
        let vm = makeVM(api, store: store)
        api.entries = [entry("other")]
        await vm.update(userID: "me", active: true).value
        let row = try XCTUnwrap(vm.rows.first)
        vm.openSheet(row)
        await vm.blockUser(row)
        XCTAssertEqual(vm.alert?.title, "Couldn't block")
        XCTAssertTrue(api.blockedUserIds.isEmpty)
        XCTAssertEqual(vm.rows, [row])
    }

    func testGuestCanReportAVisiblePlayerWithoutHidingThem() async throws {
        let api = MockBoardAPI()
        api.entries = [entry("other")]
        let vm = makeVM(api)
        await vm.update(userID: nil, active: true).value
        let row = try XCTUnwrap(vm.rows.first)
        vm.openSheet(row)
        await vm.reportUser(row)
        XCTAssertEqual(api.reportPayloads, [ReportPayload(
            targetType: .user, targetId: "other", reason: nil, deviceToken: "TEST-IFV"
        )])
        XCTAssertEqual(vm.alert?.title, "Report sent")
        api.reportError = APIError.http(500)
        vm.openSheet(row)
        await vm.reportUser(row)
        XCTAssertEqual(vm.alert?.title, "Couldn't report")
        XCTAssertEqual(vm.rows, [row])
    }

    func testInvitationsRequirePublicProfileNamedPlayerAndExplicitConfirmation() async throws {
        let api = MockBoardAPI()
        let vm = makeVM(api)
        api.entries = [entry("me", handle: "Player 019ABC"), entry("target", handle: "Player 1BAC25"), entry("unnamed")]
        await vm.update(userID: nil, active: true).value
        XCTAssertTrue(vm.rows.allSatisfy { vm.invitation(for: $0) == nil })
        api.profile = AuthMeResponse(uid: "me", handle: nil, isPublic: false, locale: "en", shadowbanned: false)
        await vm.update(userID: "me", active: true).value
        XCTAssertTrue(vm.rows.allSatisfy { vm.invitation(for: $0) == nil })
        api.profileError = APIError.http(500)
        await vm.reload().value
        XCTAssertFalse(vm.loadFailed)
        XCTAssertEqual(vm.rows.count, 3)
        XCTAssertTrue(vm.rows.allSatisfy { vm.invitation(for: $0) == nil })
        api.profileError = nil
        api.profile = AuthMeResponse(uid: "me", handle: nil, isPublic: true, locale: "en", shadowbanned: false)
        await vm.reload().value
        let choices = vm.rows.compactMap { vm.invitation(for: $0) }
        XCTAssertEqual(choices.count, 1)
        let invite = try XCTUnwrap(choices.first)
        XCTAssertEqual(invite.name, "Player 1BAC25")
        XCTAssertTrue(api.targets.isEmpty)
        api.onRequest = {
            XCTAssertTrue(vm.sendingRequest)
            XCTAssertNil(vm.alert)
            await vm.sendFriendRequest(invite)
        }
        await vm.sendFriendRequest(invite)
        await vm.sendFriendRequest(invite)
        XCTAssertEqual(api.targets, ["target"])
        XCTAssertEqual(vm.alert?.title, "Friend request pending")
        XCTAssertEqual(vm.alert?.canOpenFriends, true)
        XCTAssertFalse(vm.sendingRequest)
        await vm.setScope(.friends).value
        XCTAssertTrue(vm.rows.allSatisfy { vm.invitation(for: $0) == nil })
    }

    func testRequestCannotCrossBlockAccountSwitchOrStaleBoard() async throws {
        let api = MockBoardAPI()
        let store = MockBoardStore()
        let vm = makeVM(api, store: store)
        api.entries = [entry("target", handle: "Player 1BAC25")]
        await vm.update(userID: "me", active: true).value
        let row = try XCTUnwrap(vm.rows.first)
        let invite = try XCTUnwrap(vm.invitation(for: row))
        store.blockedIds = ["target"]
        await vm.sendFriendRequest(invite)
        store.blockedIds = []
        await vm.reload().value
        await vm.sendFriendRequest(invite)
        XCTAssertTrue(api.targets.isEmpty)
        let fresh = try XCTUnwrap(vm.invitation(for: row))
        api.onRequest = { await vm.update(userID: "other", active: true).value }
        await vm.sendFriendRequest(fresh)
        await vm.sendFriendRequest(fresh)
        XCTAssertEqual(api.targets, ["target"])
        XCTAssertNil(vm.alert)
        XCTAssertNil(vm.invitation(for: row))
        XCTAssertFalse(vm.sendingRequest)
    }

    func testRequestFailureAndMalformedResponseNeverClaimAnInvitationWasSent() async throws {
        let api = MockBoardAPI()
        let vm = makeVM(api)
        api.entries = [entry("target", handle: "Player 1BAC25")]
        await vm.update(userID: "me", active: true).value
        let row = try XCTUnwrap(vm.rows.first)
        let invite = try XCTUnwrap(vm.invitation(for: row))
        api.requestError = APIError.http(404)
        await vm.sendFriendRequest(invite)
        XCTAssertEqual(vm.alert?.title, "Couldn’t confirm the request")
        vm.alert = nil
        api.requestError = nil
        api.requestResult = FriendMutationResponse(id: "", status: "pending")
        await vm.sendFriendRequest(invite)
        XCTAssertEqual(vm.alert?.title, "Couldn’t confirm the request")
        vm.alert = nil
        api.requestResult = FriendMutationResponse(id: "known", status: "accepted")
        await vm.sendFriendRequest(invite)
        XCTAssertEqual(vm.alert?.title, "Already friends")
        XCTAssertEqual(vm.alert?.canOpenFriends, true)
        XCTAssertNil(vm.invitation(for: row))
    }

    func testBoardSheetStringsAreVerbatim() {
        XCTAssertEqual(BoardViewModel.cancelLabel, "Cancel")
        XCTAssertEqual(BoardViewModel.blockLabel, "Block this user")
        XCTAssertEqual(BoardViewModel.reportLabel, "Report this user")
    }

    // MARK: streak_days decoding (§8.13 — optional untyped extra on the entry)

    func testLeaderboardEntryDecodesOptionalStreakDays() throws {
        let json = #"{"user_id":"u1","handle":"maya","score":10,"locale":"en","streak_days":12}"#
        let decoded = try JSONDecoder().decode(LeaderboardEntry.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.streakDays, 12)

        let without = #"{"user_id":"u2","handle":null,"score":5,"locale":"en"}"#
        let decodedWithout = try JSONDecoder().decode(LeaderboardEntry.self, from: Data(without.utf8))
        XCTAssertNil(decodedWithout.streakDays)
    }
}
