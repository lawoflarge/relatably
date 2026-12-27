import Foundation

protocol FriendsAPI {
    func fetchAuthMe() async throws -> AuthMeResponse
    func setProfileVisibility(isPublic: Bool) async throws -> AuthMeResponse
    func fetchFriends(after cursor: String?) async throws -> FriendsResponse
    func acceptFriend(friendshipId: String) async throws -> FriendMutationResponse
    func removeFriend(friendshipId: String) async throws
    func blockUser(targetUserId: String) async throws
}

extension APIClient: FriendsAPI {}

extension Friendship {
    var displayName: String { SocialAccount.name(handle) }

    var avatarInitial: String {
        guard let first = handle?.trimmingCharacters(in: .whitespacesAndNewlines).first else { return "?" }
        return String(first).uppercased()
    }

    var statusTag: String {
        if status == .accepted { return String(localized: "FRIEND") }
        return direction == .incoming ? String(localized: "REQUEST RECEIVED") : String(localized: "REQUEST SENT")
    }

    var showsAccept: Bool { direction == .incoming && status == .pending }

    var removeLabel: String {
        if status == .accepted { return String(localized: "Remove from friends") }
        return direction == .incoming ? String(localized: "Decline request") : String(localized: "Cancel request")
    }
}

@MainActor
final class FriendsViewModel: ObservableObject {
    struct FriendsAlert: Equatable {
        let title: String
        let message: String
    }

    static let cancelLabel = String(localized: "Cancel")
    static let blockLabel = String(localized: "Block this user")

    @Published private(set) var friendships: [Friendship] = []
    @Published private var nextCursor: String?
    private var seenCursors = Set<String>()
    @Published private(set) var profile: AuthMeResponse?
    @Published private var pendingVisibilityOwners = Set<String>()
    @Published private(set) var loading = false
    @Published private(set) var loadFailed = false
    @Published private(set) var updating = false
    @Published private(set) var currentUserId: String?
    @Published var sheetTarget: Friendship?
    @Published var alert: FriendsAlert?

    var hasMore: Bool { nextCursor != nil }
    var savingVisibility: Bool {
        guard let currentUserId else { return false }
        return pendingVisibilityOwners.contains(currentUserId)
    }

    var headerTitle: String {
        guard !hasMore else { return String(localized: "your friends") }
        let count = friendships.filter { $0.status == .accepted }.count
        return count == 0 ? String(localized: "your friends") : String(localized: "your friends (\(count.formatted()))")
    }

    private let makeAPI: (String) -> FriendsAPI
    private let store: BoardModerationStoring
    private var api: FriendsAPI?
    private var generation = 0
    private var isActive = false

    nonisolated init(api: @escaping (String) -> FriendsAPI, store: BoardModerationStoring) {
        self.makeAPI = api
        self.store = store
    }

    nonisolated static func live() -> FriendsViewModel {
        FriendsViewModel(api: { APIClient.forSocialAccount($0) }, store: HiddenContentStore())
    }

    @discardableResult
    func update(userID: String?, active: Bool) -> Task<Void, Never> {
        isActive = active
        // The tab stays mounted. Hold the same player's in-flight change through
        // a tab switch, but invalidate visible data immediately on an auth change.
        if userID == currentUserId, savingVisibility { return Task {} }
        let account = active ? userID : nil
        guard account != currentUserId else { return Task {} }
        currentUserId = account
        api = account.map(makeAPI)
        updating = false
        alert = nil
        return reload()
    }

    @discardableResult
    func reload() -> Task<Void, Never> {
        guard !updating else { return Task {} }
        generation += 1
        profile = nil
        clearPages()
        sheetTarget = nil
        loadFailed = false
        loading = api != nil
        guard let api, let currentUserId, !savingVisibility else { return Task {} }
        let request = generation
        return Task { [weak self] in
            guard let self, self.generation == request else { return }
            do {
                let profile = try await api.fetchAuthMe()
                guard self.generation == request else { return }
                guard profile.uid == currentUserId else { throw APIError.invalidResponse }
                self.profile = profile
                guard profile.isPublic else {
                    self.loading = false
                    return
                }
                try await self.fetchFirstPage(using: api, owner: currentUserId, request: request)
                guard self.generation == request else { return }
            } catch {
                guard self.generation == request else { return }
                self.loadFailed = true
            }
            self.loading = false
        }
    }

    private func fetchFirstPage(using api: FriendsAPI, owner: String, request: Int) async throws {
        let response = try await api.fetchFriends(after: nil)
        guard generation == request, currentUserId == owner else { return }
        try appendPage(response, owner: owner)
    }

    private func clearPages() {
        friendships = []
        nextCursor = nil
        seenCursors.removeAll()
    }

    private func appendPage(_ page: FriendsResponse, owner: String) throws {
        if let next = page.nextCursor, !seenCursors.insert(next).inserted {
            throw APIError.invalidResponse
        }
        let hidden = store.blockedUserIds(owner: owner)
        var seen = Set(friendships.map(\.id))
        let visible = page.friendships.filter { row in
            SocialAccount.isRealID(row.id) && row.friendUserId != owner
                && SocialAccount.isRealID(row.friendUserId)
                && !hidden.contains(row.friendUserId) && seen.insert(row.id).inserted
        }
        friendships.append(contentsOf: visible)
        nextCursor = page.nextCursor
    }

    func loadMore() async {
        guard let api, let owner = currentUserId, let cursor = nextCursor,
              profile?.isPublic == true, !loading, !updating, sheetTarget == nil else { return }
        let request = generation
        updating = true
        defer { if generation == request { updating = false } }
        do {
            let page = try await api.fetchFriends(after: cursor)
            guard generation == request, currentUserId == owner else { return }
            try appendPage(page, owner: owner)
        } catch {
            guard generation == request else { return }
            let invalid = (error as? APIError) == .http(400) || (error as? APIError) == .invalidResponse
            alert = FriendsAlert(
                title: String(localized: "Couldn’t load more friends"),
                message: invalid ? String(localized: "Pull down to refresh your list.") : String(localized: "Tap More to try again.")
            )
        }
    }

    /// Only the confirmation button in Friends may change profile visibility.
    func changeVisibility(for shown: AuthMeResponse) async {
        guard let api, isActive, !updating, !loading, !savingVisibility, sheetTarget == nil,
              shown.uid == currentUserId, shown == profile else { return }
        let request = generation
        updating = true
        pendingVisibilityOwners.insert(shown.uid)
        let result = try? await api.setProfileVisibility(isPublic: !shown.isPublic)
        pendingVisibilityOwners.remove(shown.uid)
        guard currentUserId == shown.uid else { return }
        updating = false
        guard isActive else {
            update(userID: shown.uid, active: false)
            return
        }
        guard generation == request else {
            // Same UID, new sign-in session. Only a fresh read can populate it.
            await reload().value
            return
        }
        clearPages()
        guard let result, result.uid == shown.uid, result.isPublic != shown.isPublic else {
            // A timeout may happen after a write. Never guess which setting is live.
            profile = nil
            loadFailed = true
            alert = FriendsAlert(title: String(localized: "Couldn’t confirm the change"), message: String(localized: "Refresh to check your profile settings."))
            return
        }
        // The acknowledged setting is authoritative. A failed list read must
        // leave the privacy controls available to change it back.
        profile = result
        loadFailed = false
        guard result.isPublic else { return }
        loading = true
        defer { if generation == request { loading = false } }
        do {
            try await fetchFirstPage(using: api, owner: shown.uid, request: request)
        } catch {
            guard generation == request else { return }
            loadFailed = true
        }
    }

    private func canAct(on friendship: Friendship) -> Bool {
        !updating && friendships.contains(friendship)
            && !store.blockedUserIds(owner: currentUserId).contains(friendship.friendUserId)
    }

    func openSheet(_ friendship: Friendship) {
        guard canAct(on: friendship) else { return }
        sheetTarget = friendship
    }

    func accept(_ friendship: Friendship) async {
        guard let api, friendship.showsAccept, canAct(on: friendship) else { return }
        let request = generation
        updating = true
        defer { if generation == request { updating = false } }
        do {
            let result = try await api.acceptFriend(friendshipId: friendship.id)
            guard generation == request else { return }
            guard result.id == friendship.id, result.status == "accepted" else {
                throw APIError.invalidResponse
            }
            // Refresh independently so a read failure doesn't undo a confirmed acceptance.
            updating = false
            await reload().value
        } catch {
            guard generation == request else { return }
            alert = FriendsAlert(title: String(localized: "Couldn't accept"), message: String(localized: "Refresh to check this request and try again."))
        }
    }

    func remove(_ friendship: Friendship) async {
        guard let api, sheetTarget == friendship, canAct(on: friendship) else { return }
        sheetTarget = nil
        let request = generation
        updating = true
        defer { if generation == request { updating = false } }
        do {
            try await api.removeFriend(friendshipId: friendship.id)
            guard generation == request else { return }
            friendships.removeAll { $0.id == friendship.id }
        } catch {
            guard generation == request else { return }
            alert = FriendsAlert(title: String(localized: "Couldn't remove"), message: String(localized: "Refresh and try again."))
        }
    }

    func block(_ friendship: Friendship) async {
        guard let api, let owner = currentUserId, sheetTarget == friendship, canAct(on: friendship) else { return }
        sheetTarget = nil
        do {
            try store.addBlockedUser(userId: friendship.friendUserId, handle: friendship.handle, owner: currentUserId)
        } catch {
            alert = FriendsAlert(title: String(localized: "Couldn't block"), message: String(localized: "Please try again."))
            return
        }
        friendships.removeAll { $0.friendUserId == friendship.friendUserId }
        let request = generation
        updating = true
        defer { if generation == request { updating = false } }
        do {
            try await api.blockUser(targetUserId: friendship.friendUserId)
            guard generation == request, currentUserId == owner else { return }
            store.confirmBlock(userId: friendship.friendUserId, owner: owner)
            alert = FriendsAlert(title: String(localized: "Blocked"), message: String(localized: "This player is hidden from the Board and Friends."))
        } catch {
            guard generation == request else { return }
            alert = FriendsAlert(title: String(localized: "Blocked on this device"), message: String(localized: "The block couldn’t sync to your account."))
        }
    }
}
