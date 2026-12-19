import XCTest
@testable import Relatably

@MainActor
private final class MockFriendsAPI: FriendsAPI {
    var uid = "me"
    var isPublic = true
    var profileError: Error?
    var visibilityError: Error?
    var onVisibilityChange: (() async -> Void)?
    private(set) var profileReads = 0
    private(set) var visibilityChanges: [Bool] = []
    var friendships: [Friendship] = []
    var nextCursor: String?
    private(set) var cursors: [String?] = []
    var fetchError: Error?
    var onFetch: (() async -> Void)?
    private(set) var fetchCalls = 0

    var acceptResult: Result<FriendMutationResponse, Error> =
        .success(FriendMutationResponse(id: "f1", status: "accepted"))
    var onAccept: (() async -> Void)?
    private(set) var acceptedIds: [String] = []

    var removeError: Error?
    private(set) var removedIds: [String] = []

    var blockError: Error?
    private(set) var blockedUserIds: [String] = []

    private var profile: AuthMeResponse {
        AuthMeResponse(uid: uid, handle: nil, isPublic: isPublic, locale: "en", shadowbanned: false)
    }

    func fetchAuthMe() async throws -> AuthMeResponse {
        profileReads += 1
        if let profileError { throw profileError }
        return profile
    }

    func setProfileVisibility(isPublic: Bool) async throws -> AuthMeResponse {
        visibilityChanges.append(isPublic)
        let hook = onVisibilityChange
        onVisibilityChange = nil
        await hook?()
        if let visibilityError { throw visibilityError }
        self.isPublic = isPublic
        return profile
    }

    func fetchFriends(after cursor: String?) async throws -> FriendsResponse {
        fetchCalls += 1
        cursors.append(cursor)
        let result = FriendsResponse(friendships: friendships, nextCursor: nextCursor)
        let hook = onFetch
        onFetch = nil
        await hook?()
        if let fetchError { throw fetchError }
        return result
    }

    func acceptFriend(friendshipId: String) async throws -> FriendMutationResponse {
        acceptedIds.append(friendshipId)
        let hook = onAccept
        onAccept = nil
        await hook?()
        return try acceptResult.get()
    }

    func removeFriend(friendshipId: String) async throws {
        removedIds.append(friendshipId)
        if let removeError { throw removeError }
    }

    func blockUser(targetUserId: String) async throws {
        blockedUserIds.append(targetUserId)
        if let blockError { throw blockError }
    }
}

private func friendship(
    id: String = "f1",
    userId: String = "u-2",
    handle: String? = "alice",
    locale: String = "en",
    status: Friendship.Status = .accepted,
    direction: Friendship.Direction = .outgoing
) -> Friendship {
    Friendship(
        id: id,
        friendUserId: userId,
        handle: handle,
        locale: locale,
        status: status,
        direction: direction
    )
}

@MainActor
final class FriendsViewModelTests: XCTestCase {
    private func makeVM(_ api: MockFriendsAPI, store: MockBoardStore = MockBoardStore()) -> FriendsViewModel {
        FriendsViewModel(api: { _ in api }, store: store)
    }

    func testOnlyAnActiveSignedInAccountFetchesAndSignOutClearsPrivateRows() async {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        let row = friendship()
        api.friendships = [row]
        await vm.update(userID: nil, active: true).value
        await vm.update(userID: "me", active: false).value
        XCTAssertEqual(api.fetchCalls, 0)
        await vm.update(userID: "me", active: true).value
        await vm.update(userID: "me", active: true).value
        XCTAssertEqual(api.fetchCalls, 1)
        XCTAssertEqual(vm.friendships, [row])
        vm.openSheet(row)
        XCTAssertEqual(vm.sheetTarget, row)
        await vm.update(userID: nil, active: true).value
        XCTAssertTrue(vm.friendships.isEmpty)
        XCTAssertNil(vm.profile)
        XCTAssertNil(vm.sheetTarget)
        XCTAssertNil(vm.currentUserId)
        await vm.remove(row)
        await vm.block(row)
        XCTAssertTrue(api.removedIds.isEmpty)
        XCTAssertTrue(api.blockedUserIds.isEmpty)
        XCTAssertEqual(api.fetchCalls, 1)
    }

    func testPrivateProfileNeedsAnExplicitActionToShareAndCanWithdraw() async throws {
        let api = MockFriendsAPI()
        api.isPublic = false
        api.friendships = [friendship()]
        let vm = makeVM(api)
        await vm.update(userID: "me", active: true).value
        await vm.reload().value
        XCTAssertEqual(api.profileReads, 2)
        XCTAssertTrue(api.visibilityChanges.isEmpty)
        XCTAssertEqual(api.fetchCalls, 0)
        XCTAssertTrue(vm.friendships.isEmpty)
        let privateProfile = try XCTUnwrap(vm.profile)
        XCTAssertFalse(privateProfile.isPublic)
        api.onVisibilityChange = { await vm.changeVisibility(for: privateProfile) }
        await vm.changeVisibility(for: privateProfile)
        XCTAssertEqual(api.visibilityChanges, [true])
        XCTAssertEqual(api.fetchCalls, 1)
        XCTAssertEqual(vm.friendships, api.friendships)
        let publicProfile = try XCTUnwrap(vm.profile)
        XCTAssertTrue(publicProfile.isPublic)
        await vm.changeVisibility(for: privateProfile)
        await vm.changeVisibility(for: publicProfile)
        XCTAssertEqual(api.visibilityChanges, [true, false])
        XCTAssertEqual(api.fetchCalls, 1)
        XCTAssertEqual(vm.profile, privateProfile)
        XCTAssertTrue(vm.friendships.isEmpty)
    }

    func testWrongAccountOrUnavailableProfileNeverDisplaysFriendsOrDefaultsToPublic() async {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        api.uid = "other"
        await vm.update(userID: "me", active: true).value
        XCTAssertNil(vm.profile)
        XCTAssertTrue(vm.loadFailed)
        api.uid = "me"
        api.profileError = APIError.http(503)
        await vm.reload().value
        XCTAssertNil(vm.profile)
        XCTAssertTrue(vm.loadFailed)
        XCTAssertTrue(api.visibilityChanges.isEmpty)
        XCTAssertEqual(api.fetchCalls, 0)
    }

    func testVisibilityChangeIsBoundToTheProfileThePlayerConfirmed() async throws {
        let first = MockFriendsAPI()
        let second = MockFriendsAPI()
        second.uid = "other"
        second.friendships = [friendship(id: "new")]
        let vm = FriendsViewModel(api: { $0 == "me" ? first : second }, store: MockBoardStore())
        await vm.update(userID: "me", active: true).value
        let shown = try XCTUnwrap(vm.profile)
        first.onVisibilityChange = { await vm.update(userID: "other", active: true).value }
        await vm.changeVisibility(for: shown)
        await vm.changeVisibility(for: shown)
        XCTAssertEqual(vm.profile?.uid, "other")
        XCTAssertEqual(vm.friendships, second.friendships)
        XCTAssertEqual(first.visibilityChanges, [false])
        XCTAssertTrue(second.visibilityChanges.isEmpty)
        XCTAssertNil(vm.alert)
        XCTAssertFalse(vm.updating)
    }

    func testVisibilityChangeSurvivesLeavingAndReenteringWithoutAStaleRead() async throws {
        for initiallyPublic in [true, false] {
            let api = MockFriendsAPI()
            api.isPublic = initiallyPublic
            api.friendships = [friendship()]
            let vm = makeVM(api)
            await vm.update(userID: "me", active: true).value
            let shown = try XCTUnwrap(vm.profile)
            api.onVisibilityChange = {
                await vm.update(userID: "me", active: false).value
                await vm.update(userID: "me", active: true).value
                await vm.reload().value
                await vm.changeVisibility(for: shown)
                XCTAssertTrue(vm.savingVisibility)
                XCTAssertEqual(vm.profile, shown)
                XCTAssertEqual(api.profileReads, 1)
            }
            await vm.changeVisibility(for: shown)
            XCTAssertEqual(api.visibilityChanges, [!initiallyPublic])
            XCTAssertEqual(vm.profile?.isPublic, !initiallyPublic)
            XCTAssertEqual(vm.friendships, initiallyPublic ? [] : api.friendships)
            XCTAssertFalse(vm.savingVisibility)
            XCTAssertFalse(vm.updating)
            XCTAssertFalse(vm.loading)
        }
    }

    func testVisibilityWriteCompletingOffscreenReadsOnlyOnReactivation() async throws {
        let api = MockFriendsAPI()
        api.isPublic = false
        let vm = makeVM(api)
        await vm.update(userID: "me", active: true).value
        let shown = try XCTUnwrap(vm.profile)
        api.onVisibilityChange = { await vm.update(userID: "me", active: false).value }
        await vm.changeVisibility(for: shown)
        XCTAssertNil(vm.profile)
        XCTAssertEqual(api.fetchCalls, 0)
        XCTAssertEqual(api.profileReads, 1)
        await vm.update(userID: "me", active: true).value
        XCTAssertEqual(api.profileReads, 2)
        XCTAssertEqual(api.fetchCalls, 1)
        XCTAssertEqual(vm.profile?.isPublic, true)
    }

    func testVisibilityWriteCannotPopulateLaterSignInEvenWithTheSameUID() async throws {
        let old = MockFriendsAPI()
        let fresh = MockFriendsAPI()
        fresh.friendships = [friendship(id: "fresh")]
        var current = old
        let vm = FriendsViewModel(api: { _ in current }, store: MockBoardStore())
        await vm.update(userID: "me", active: true).value
        let shown = try XCTUnwrap(vm.profile)
        old.onVisibilityChange = {
            await vm.update(userID: nil, active: true).value
            current = fresh
            await vm.update(userID: "me", active: true).value
            XCTAssertNil(vm.profile)
            XCTAssertEqual(fresh.profileReads, 0)
            XCTAssertTrue(vm.savingVisibility)
        }
        await vm.changeVisibility(for: shown)
        XCTAssertEqual(fresh.profileReads, 1)
        XCTAssertEqual(vm.friendships, fresh.friendships)
        XCTAssertEqual(vm.profile?.isPublic, true)
    }

    func testTimeoutClearsUnknownVisibilityAndOffersReadOnlyRetry() async throws {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        api.friendships = [friendship()]
        await vm.update(userID: "me", active: true).value
        api.visibilityError = URLError(.timedOut)
        api.onVisibilityChange = {
            await vm.update(userID: "me", active: false).value
            await vm.update(userID: "me", active: true).value
        }
        let profile = try XCTUnwrap(vm.profile)
        await vm.changeVisibility(for: profile)
        XCTAssertFalse(vm.savingVisibility)
        XCTAssertEqual(api.profileReads, 1)
        XCTAssertNil(vm.profile)
        XCTAssertTrue(vm.loadFailed)
        XCTAssertTrue(vm.friendships.isEmpty)
        XCTAssertNotNil(vm.alert)
        api.isPublic = false
        await vm.reload().value
        XCTAssertEqual(vm.profile?.isPublic, false)
        XCTAssertEqual(api.visibilityChanges, [false])
        XCTAssertFalse(vm.loadFailed)
    }

    func testMoreIsExplicitEvenAfterEmptyPagesAndOnlyFinalPageShowsCount() async {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        api.friendships = [friendship(id: "legacy", userId: "demo-player")]
        api.nextCursor = "one"
        await vm.update(userID: "me", active: true).value
        XCTAssertTrue(vm.friendships.isEmpty)
        XCTAssertTrue(vm.hasMore)
        XCTAssertEqual(api.cursors, [nil])
        api.friendships = [friendship()]
        api.nextCursor = "two"
        api.onFetch = { await vm.loadMore() }
        await vm.loadMore()
        XCTAssertEqual(vm.friendships, [friendship()])
        XCTAssertEqual(vm.headerTitle, "your friends")
        XCTAssertTrue(vm.hasMore)
        XCTAssertEqual(api.cursors, [nil, "one"])
        api.friendships = []
        api.nextCursor = "three"
        await vm.loadMore()
        XCTAssertTrue(vm.hasMore)
        let second = friendship(id: "f2", userId: "u-3")
        api.friendships = [friendship(), second, second]
        api.nextCursor = nil
        await vm.loadMore()
        await vm.loadMore()
        XCTAssertFalse(vm.hasMore)
        XCTAssertEqual(vm.friendships, [friendship(), second])
        XCTAssertEqual(vm.headerTitle, "your friends (2)")
        XCTAssertEqual(api.cursors, [nil, "one", "two", "three"])
        XCTAssertEqual(api.profileReads, 1)
    }

    func testFailedOrRepeatedCursorPreservesRowsAndRefreshStartsOver() async {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        api.friendships = [friendship()]
        api.nextCursor = "one"
        await vm.update(userID: "me", active: true).value
        api.friendships = [friendship(id: "new", userId: "u-3")]
        for error in [APIError.http(503), .http(400), nil] as [APIError?] {
            api.fetchError = error
            vm.alert = nil
            await vm.loadMore()
            XCTAssertNotNil(vm.alert)
            XCTAssertTrue(vm.hasMore)
            XCTAssertEqual(vm.friendships, [friendship()])
            XCTAssertFalse(vm.updating)
        }
        vm.alert = nil
        api.nextCursor = nil
        await vm.reload().value
        XCTAssertEqual(api.cursors, [nil, "one", "one", "one", nil])
        XCTAssertEqual(vm.friendships, api.friendships)
        XCTAssertFalse(vm.hasMore)
    }

    func testSigningOutDuringMoreDropsOldPagesAndCursor() async {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        api.nextCursor = "one"
        api.friendships = [friendship()]
        await vm.update(userID: "me", active: true).value
        api.onFetch = { await vm.update(userID: nil, active: true).value }
        api.nextCursor = "two"
        await vm.loadMore()
        await vm.loadMore()
        XCTAssertEqual(api.cursors, [nil, "one"])
        XCTAssertTrue(vm.friendships.isEmpty)
        XCTAssertFalse(vm.hasMore)
        XCTAssertFalse(vm.updating)
        XCTAssertNil(vm.alert)
    }

    func testReadFailureAllowsRetryAndEmptySuccessClearsTheError() async {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        api.fetchError = APIError.http(500)
        await vm.update(userID: "me", active: true).value
        XCTAssertTrue(vm.loadFailed)
        XCTAssertFalse(vm.loading)
        api.fetchError = nil
        await vm.reload().value
        XCTAssertFalse(vm.loadFailed)
        XCTAssertTrue(vm.friendships.isEmpty)
        XCTAssertEqual(vm.headerTitle, "your friends")
        XCTAssertEqual(api.fetchCalls, 2)
    }

    func testDirectAccountSwitchCannotRevealEarlierResults() async {
        let first = MockFriendsAPI()
        let second = MockFriendsAPI()
        first.uid = "first"
        second.uid = "second"
        first.friendships = [friendship(id: "old")]
        second.friendships = [friendship(id: "new")]
        let vm = FriendsViewModel(api: { $0 == "first" ? first : second }, store: MockBoardStore())
        first.onFetch = { await vm.update(userID: "second", active: true).value }
        await vm.update(userID: "first", active: true).value
        XCTAssertEqual(vm.friendships, second.friendships)
        XCTAssertEqual(vm.currentUserId, "second")
    }

    func testCountsOnlyAcceptedVisibleFriendsAndReadsBlocksOnEachActivation() async {
        let api = MockFriendsAPI()
        let store = MockBoardStore()
        let vm = makeVM(api, store: store)
        let incoming = friendship(id: "p", userId: "pending", status: .pending, direction: .incoming)
        api.friendships = [
            friendship(), friendship(), incoming, friendship(id: "f2", userId: "me"),
            friendship(id: "f3", userId: "demo-maya"), friendship(id: "f4", userId: ""),
            friendship(id: "", userId: "missing"),
        ]
        await vm.update(userID: "me", active: true).value
        XCTAssertEqual(vm.friendships, [friendship(), incoming])
        XCTAssertEqual(vm.headerTitle, "your friends (1)")
        await vm.update(userID: "me", active: false).value
        store.blockedIds = ["u-2"]
        await vm.update(userID: "me", active: true).value
        XCTAssertEqual(vm.friendships, [incoming])
        XCTAssertEqual(vm.headerTitle, "your friends")
        vm.openSheet(friendship())
        XCTAssertNil(vm.sheetTarget)
    }

    func testOnlyIncomingRequestsCanBeAcceptedAndSuccessRefreshesOnce() async {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        let incoming = friendship(status: .pending, direction: .incoming)
        let outgoing = friendship(id: "f2", userId: "second", status: .pending)
        let accepted = friendship(id: "f3", userId: "third")
        api.friendships = [incoming, outgoing, accepted]
        await vm.update(userID: "me", active: true).value
        await vm.accept(outgoing)
        await vm.accept(accepted)
        await vm.accept(friendship(id: "missing", status: .pending, direction: .incoming))
        XCTAssertTrue(api.acceptedIds.isEmpty)
        api.onAccept = {
            await vm.accept(incoming)
            api.friendships = [friendship(direction: .incoming)]
        }
        await vm.accept(incoming)
        XCTAssertEqual(api.acceptedIds, [incoming.id])
        XCTAssertEqual(api.fetchCalls, 2)
        XCTAssertEqual(vm.friendships, api.friendships)
        XCTAssertFalse(vm.updating)
        XCTAssertNil(vm.alert)
    }

    func testAcceptanceFailureAndMismatchedResponseKeepRequestAvailable() async {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        let incoming = friendship(status: .pending, direction: .incoming)
        api.friendships = [incoming]
        await vm.update(userID: "me", active: true).value
        api.acceptResult = .failure(APIError.http(401))
        await vm.accept(incoming)
        XCTAssertEqual(vm.alert?.title, "Couldn't accept")
        vm.alert = nil
        api.acceptResult = .success(FriendMutationResponse(id: "other", status: "accepted"))
        await vm.accept(incoming)
        XCTAssertEqual(vm.alert?.title, "Couldn't accept")
        XCTAssertEqual(vm.friendships, [incoming])
        XCTAssertEqual(api.fetchCalls, 1)
    }

    func testAcceptedRequestFollowedByReadFailureShowsARetryInsteadOfASpuriousRejection() async {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        let incoming = friendship(status: .pending, direction: .incoming)
        api.friendships = [incoming]
        await vm.update(userID: "me", active: true).value
        api.fetchError = APIError.http(500)
        await vm.accept(incoming)
        XCTAssertTrue(vm.loadFailed)
        XCTAssertTrue(vm.friendships.isEmpty)
        XCTAssertNil(vm.alert)
    }

    func testSignOutDuringAcceptanceIgnoresCompletionAndDoesNotRefetch() async {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        let incoming = friendship(status: .pending, direction: .incoming)
        api.friendships = [incoming]
        await vm.update(userID: "me", active: true).value
        api.onAccept = { await vm.update(userID: nil, active: true).value }
        await vm.accept(incoming)
        XCTAssertEqual(api.fetchCalls, 1)
        XCTAssertTrue(vm.friendships.isEmpty)
        XCTAssertNil(vm.alert)
        XCTAssertFalse(vm.updating)
    }

    func testDeclineCancelAndRemoveDropOnlyConfirmedRows() async {
        let api = MockFriendsAPI()
        let vm = makeVM(api)
        let incoming = friendship(id: "p", userId: "p", status: .pending, direction: .incoming)
        let outgoing = friendship(id: "q", userId: "q", status: .pending)
        api.friendships = [incoming, outgoing, friendship()]
        await vm.update(userID: "me", active: true).value
        api.removeError = APIError.http(500)
        vm.openSheet(incoming)
        await vm.remove(incoming)
        XCTAssertEqual(vm.alert?.title, "Couldn't remove")
        XCTAssertEqual(vm.friendships, api.friendships)
        api.removeError = nil
        for row in api.friendships {
            vm.openSheet(row)
            await vm.remove(row)
            XCTAssertFalse(vm.friendships.contains(row))
        }
        XCTAssertEqual(api.removedIds, ["p", "p", "q", "f1"])
    }

    func testBlockHidesLocallyEvenWhenRemoteFailsAndSurvivesARefresh() async {
        let api = MockFriendsAPI()
        let store = MockBoardStore()
        let vm = makeVM(api, store: store)
        let row = friendship()
        api.friendships = [row]
        await vm.update(userID: "me", active: true).value
        api.blockError = APIError.http(500)
        vm.openSheet(row)
        await vm.block(row)
        XCTAssertEqual(api.blockedUserIds, [row.friendUserId])
        XCTAssertEqual(store.blockedUserIds(owner: "me"), [row.friendUserId])
        XCTAssertTrue(store.blockedUserIds(owner: "other").isEmpty)
        XCTAssertTrue(store.confirmed.isEmpty)
        XCTAssertTrue(vm.friendships.isEmpty)
        XCTAssertEqual(vm.alert?.title, "Blocked on this device")
        await vm.reload().value
        XCTAssertTrue(vm.friendships.isEmpty)
    }

    func testBlockReportsLocalFailureAndCanRetry() async {
        let api = MockFriendsAPI()
        let store = MockBoardStore()
        let vm = makeVM(api, store: store)
        let row = friendship()
        api.friendships = [row]
        await vm.update(userID: "me", active: true).value
        store.addError = APIError.invalidResponse
        vm.openSheet(row)
        await vm.block(row)
        XCTAssertEqual(vm.alert?.title, "Couldn't block")
        XCTAssertEqual(vm.friendships, [row])
        XCTAssertTrue(api.blockedUserIds.isEmpty)
        store.addError = nil
        vm.openSheet(row)
        await vm.block(row)
        XCTAssertEqual(vm.alert?.title, "Blocked")
        XCTAssertEqual(store.confirmed.first?.owner, "me")
        XCTAssertEqual(store.confirmed.first?.userId, row.friendUserId)
        XCTAssertTrue(vm.friendships.isEmpty)
    }

    func testLabelsDescribeSupportedOperationsWithoutExposingUserIDs() {
        let incoming = friendship(handle: nil, status: .pending, direction: .incoming)
        let outgoing = friendship(handle: "  ", status: .pending)
        XCTAssertEqual(incoming.displayName, "Unnamed player")
        XCTAssertEqual(incoming.avatarInitial, "?")
        XCTAssertEqual(outgoing.displayName, "Unnamed player")
        XCTAssertEqual(incoming.statusTag, "REQUEST RECEIVED")
        XCTAssertEqual(outgoing.statusTag, "REQUEST SENT")
        XCTAssertTrue(incoming.showsAccept)
        XCTAssertFalse(outgoing.showsAccept)
        XCTAssertEqual(incoming.removeLabel, "Decline request")
        XCTAssertEqual(outgoing.removeLabel, "Cancel request")
        XCTAssertEqual(friendship().removeLabel, "Remove from friends")
        XCTAssertEqual(friendship().statusTag, "FRIEND")
        XCTAssertEqual(friendship().avatarInitial, "A")
        XCTAssertEqual(friendship().displayName, "alice")
        XCTAssertFalse(friendship().showsAccept)
        XCTAssertEqual(FriendsViewModel.blockLabel, "Block this user")
        XCTAssertEqual(FriendsViewModel.cancelLabel, "Cancel")
    }
}
