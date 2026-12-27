import Foundation

protocol BoardAPI {
    func fetchAuthMe() async throws -> AuthMeResponse
    func requestFriend(targetUserId: String) async throws -> FriendMutationResponse
    func fetchLeaderboard(
        period: LeaderboardPeriod,
        scope: LeaderboardScope,
        limit: Int?
    ) async throws -> LeaderboardResponse
    func blockUser(targetUserId: String) async throws
    func reportContent(_ payload: ReportPayload) async throws
}

extension APIClient: BoardAPI {}

protocol BoardModerationStoring {
    func blockedUserIds(owner: String?) -> Set<String>
    func addBlockedUser(userId: String, handle: String?, owner: String?) throws
    func confirmBlock(userId: String, owner: String)
}

extension HiddenContentStore: BoardModerationStoring {}

enum SocialAccount {
    // Older servers return seeded demo accounts even for a successful, empty query.
    static func isRealID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && !id.contains("/")
            && id == id.trimmingCharacters(in: .whitespacesAndNewlines)
            && !id.lowercased().hasPrefix("demo-")
    }

    static func name(_ handle: String?) -> String {
        let name = handle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? String(localized: "Unnamed player") : name
    }
}

@MainActor
final class BoardViewModel: ObservableObject {
    struct Row: Equatable, Identifiable {
        let entry: LeaderboardEntry
        let rank: Int?
        var id: String { entry.userId }
    }

    struct BoardAlert: Equatable {
        let title: String
        let message: String
        var canOpenFriends = false
    }

    struct Invitation: Equatable {
        fileprivate let owner: String
        fileprivate let row: Row
        fileprivate let generation: Int
        var name: String { SocialAccount.name(row.entry.handle) }
        var score: Int { row.entry.score }
    }

    static let cancelLabel = String(localized: "Cancel")
    static let blockLabel = String(localized: "Block this user")
    static let reportLabel = String(localized: "Report this user")

    @Published private(set) var period: LeaderboardPeriod = .daily
    @Published private(set) var scope: LeaderboardScope = .global
    @Published private(set) var rows: [Row] = []
    @Published private(set) var partialScores = false
    var scopeNotice: String? {
        guard partialScores else { return nil }
        return scope == .friends ? String(localized: "Scores from a selection of friends") : String(localized: "Showing a limited set of public scores")
    }
    var emptyLabel: String {
        if loadFailed { return String(localized: "Couldn’t load the Board.") }
        return partialScores ? String(localized: "No public scores in this selection.") : String(localized: "No public scores here for this period.")
    }
    @Published private(set) var loading = true
    @Published private(set) var loadFailed = false
    @Published private(set) var currentUserId: String?
    @Published private var requestsEnabled = false
    @Published private var knownConnections = Set<String>()
    @Published private(set) var sendingRequest = false
    @Published var sheetTarget: Row?
    @Published var alert: BoardAlert?

    private let makeAPI: (String?) -> BoardAPI
    private let store: BoardModerationStoring
    private let deviceTokenProvider: DeviceTokenProvider
    private var api: BoardAPI?
    private var generation = 0

    nonisolated init(
        api: @escaping (String?) -> BoardAPI,
        store: BoardModerationStoring,
        deviceTokenProvider: DeviceTokenProvider
    ) {
        self.makeAPI = api
        self.store = store
        self.deviceTokenProvider = deviceTokenProvider
    }

    nonisolated static func live() -> BoardViewModel {
        BoardViewModel(
            api: { APIClient.forSocialAccount($0) },
            store: HiddenContentStore(),
            deviceTokenProvider: DeviceTokenProvider()
        )
    }

    // Tabs stay mounted. Re-read blocks on every activation and discard private
    // results immediately when the account changes, even on a direct A → B switch.
    @discardableResult
    func update(userID: String?, active: Bool) -> Task<Void, Never> {
        guard active != (api != nil) || currentUserId != userID else { return Task {} }
        if currentUserId != userID { scope = .global }
        currentUserId = userID
        api = active ? makeAPI(userID) : nil
        alert = nil
        return reload()
    }

    @discardableResult
    func setPeriod(_ newPeriod: LeaderboardPeriod) -> Task<Void, Never> {
        guard newPeriod != period, newPeriod != .weekly else { return Task {} }
        period = newPeriod
        return reload()
    }

    @discardableResult
    func setScope(_ newScope: LeaderboardScope) -> Task<Void, Never> {
        guard newScope != scope, newScope == .global || currentUserId != nil else { return Task {} }
        scope = newScope
        return reload()
    }

    @discardableResult
    func reload() -> Task<Void, Never> {
        generation += 1
        rows = []
        partialScores = false
        requestsEnabled = false
        knownConnections.removeAll()
        sendingRequest = false
        sheetTarget = nil
        loadFailed = false
        loading = api != nil
        guard let api else { return Task {} }
        let request = generation
        let period = period
        let scope = scope
        return Task { [weak self] in
            guard let self, self.generation == request else { return }
            do {
                let result = try await api.fetchLeaderboard(period: period, scope: scope, limit: nil)
                guard self.generation == request else { return }
                self.partialScores = result.partial == true
                let hidden = self.store.blockedUserIds(owner: self.currentUserId)
                var seen = Set<String>()
                self.rows = result.entries.compactMap { entry in
                    guard SocialAccount.isRealID(entry.userId), !hidden.contains(entry.userId),
                          seen.insert(entry.userId).inserted else { return nil }
                    // Daily rank is global. Filtering can leave gaps. Aggregate scores have no rank.
                    let rank = period == .daily ? entry.dailyRank.flatMap { $0 > 0 ? $0 : nil } : nil
                    return Row(entry: entry, rank: rank)
                }
            } catch {
                guard self.generation == request else { return }
                self.loadFailed = true
            }
            self.loading = false
            // A profile failure must not block reading scores or reporting a player.
            guard scope == .global, let owner = self.currentUserId,
                  self.rows.contains(where: { $0.id != owner }),
                  let profile = try? await api.fetchAuthMe(),
                  self.generation == request, self.currentUserId == owner,
                  profile.uid == owner, profile.isPublic, !profile.shadowbanned else { return }
            self.requestsEnabled = true
        }
    }

    func canInvite(_ row: Row) -> Bool {
        guard requestsEnabled, scope == .global, row.id != currentUserId,
              !knownConnections.contains(row.id),
              let name = row.entry.handle?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !name.isEmpty && name != row.id
    }

    func invitation(for row: Row) -> Invitation? {
        guard let owner = currentUserId, canInvite(row), rows.contains(row),
              sheetTarget == nil, !sendingRequest,
              !store.blockedUserIds(owner: owner).contains(row.id) else { return nil }
        return Invitation(owner: owner, row: row, generation: generation)
    }

    /// Only the confirmation button sends a request. The server verifies both
    /// profiles and block directions again, including changes since the Board loaded.
    func sendFriendRequest(_ shown: Invitation) async {
        guard let api, invitation(for: shown.row) == shown else { return }
        sendingRequest = true
        defer { if generation == shown.generation { sendingRequest = false } }
        do {
            let result = try await api.requestFriend(targetUserId: shown.row.id)
            guard generation == shown.generation, currentUserId == shown.owner else { return }
            guard SocialAccount.isRealID(result.id), ["pending", "accepted"].contains(result.status) else {
                throw APIError.invalidResponse
            }
            knownConnections.insert(shown.row.id)
            // Pending may also be an incoming request. Never imply who initiated it.
            alert = BoardAlert(
                title: result.status == "accepted" ? String(localized: "Already friends") : String(localized: "Friend request pending"),
                message: String(localized: "Open Friends to manage your connection with \(shown.name)."),
                canOpenFriends: true
            )
        } catch {
            guard generation == shown.generation, currentUserId == shown.owner else { return }
            alert = BoardAlert(
                title: String(localized: "Couldn’t confirm the request"),
                message: String(localized: "Check Friends before you try again. Both players need public profiles."),
                canOpenFriends: true
            )
        }
    }

    func openSheet(_ row: Row) {
        guard !sendingRequest, rows.contains(row), row.id != currentUserId,
              !store.blockedUserIds(owner: currentUserId).contains(row.id) else { return }
        sheetTarget = row
    }

    func blockUser(_ row: Row) async {
        guard let api, sheetTarget == row else { return }
        sheetTarget = nil
        do {
            try store.addBlockedUser(userId: row.id, handle: row.entry.handle, owner: currentUserId)
        } catch {
            alert = BoardAlert(title: String(localized: "Couldn't block"), message: String(localized: "Please try again."))
            return
        }
        rows.removeAll { $0.id == row.id }
        guard let owner = currentUserId else {
            alert = BoardAlert(title: String(localized: "Blocked on this device"), message: String(localized: "This player is hidden from the Board and Friends."))
            return
        }
        let request = generation
        do {
            try await api.blockUser(targetUserId: row.id)
            guard currentUserId == owner, self.api != nil else { return }
            store.confirmBlock(userId: row.id, owner: owner)
            guard generation == request else { return }
            alert = BoardAlert(title: String(localized: "Blocked"), message: String(localized: "This player is hidden from the Board and Friends."))
        } catch {
            guard generation == request else { return }
            alert = BoardAlert(title: String(localized: "Blocked on this device"), message: String(localized: "The block couldn’t sync to your account."))
        }
    }

    func reportUser(_ row: Row) async {
        guard let api, sheetTarget == row else { return }
        sheetTarget = nil
        let request = generation
        do {
            try await api.reportContent(ReportPayload(
                targetType: .user,
                targetId: row.id,
                reason: nil,
                deviceToken: deviceTokenProvider.deviceToken()
            ))
            guard generation == request else { return }
            alert = BoardAlert(title: String(localized: "Report sent"), message: String(localized: "Thanks for reporting this player."))
        } catch {
            guard generation == request else { return }
            alert = BoardAlert(title: String(localized: "Couldn't report"), message: String(localized: "Please try again."))
        }
    }
}
