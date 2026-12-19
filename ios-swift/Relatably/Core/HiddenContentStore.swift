import Foundation

// Port of `src/lib/hiddenContentStore.ts` (core-libs.md §6).
// User-managed lists of UGC the local user has chosen not to see; backs the
// Hide-cluster / Block-user mechanisms required by App Review Guideline 1.2.
// UserDefaults, NOT Keychain: the RN source deliberately used AsyncStorage
// "because Keychain has a ~2KB-per-value limit on iOS that can fail for
// power users" — these JSON arrays are unbounded.
//
// Rules preserved 1:1 (the ME tab renders these lists):
// - JSON field names/shapes are load-bearing: {id,text,hidden_at} /
//   {user_id,handle,blocked_at}; timestamps are ms-epoch JSON NUMBERS.
// - Insert at the FRONT (RN unshift) — newest first.
// - Idempotent by id/user_id — duplicate adds silently ignored (first write
//   wins for text/handle and timestamp).
// - Corrupt / missing / non-array stored JSON reads as empty, never throws.

struct HiddenCluster: Codable, Equatable, Sendable {
    let id: String
    let text: String
    /// Milliseconds since epoch (JS `Date.now()`), stored as a JSON number.
    let hidden_at: Int
}

struct BlockedUser: Codable, Equatable, Sendable {
    let user_id: String
    let handle: String?
    /// Milliseconds since epoch (JS `Date.now()`), stored as a JSON number.
    let blocked_at: Int
    /// Device-only blocks and legacy rows omit this field.
    var confirmedOnServer: Bool?

    enum CodingKeys: String, CodingKey {
        case user_id, handle, blocked_at, confirmedOnServer
    }

    // Custom encode: the RN app wrote `handle: null` explicitly; synthesized
    // Codable would OMIT the key for nil, changing the on-disk JSON shape.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(user_id, forKey: .user_id)
        if let handle {
            try container.encode(handle, forKey: .handle)
        } else {
            try container.encodeNil(forKey: .handle)
        }
        try container.encode(blocked_at, forKey: .blocked_at)
        try container.encodeIfPresent(confirmedOnServer, forKey: .confirmedOnServer)
    }
}

struct HiddenContentStore {

    static let hiddenKey = "ugc_hidden_clusters_v1"
    static let blockedKey = "ugc_blocked_users_v1"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: - Hidden clusters

    func hiddenClusters() -> [HiddenCluster] {
        readJson(Self.hiddenKey)
    }

    func hideCluster(id: String, text: String) {
        var list = hiddenClusters()
        guard !list.contains(where: { $0.id == id }) else { return }
        list.insert(HiddenCluster(id: id, text: text, hidden_at: Self.nowMs()), at: 0)
        writeJson(Self.hiddenKey, list)
    }

    func unhideCluster(id: String) {
        writeJson(Self.hiddenKey, hiddenClusters().filter { $0.id != id })
    }

    /// Ids only, for O(1) filtering in feeds.
    func hiddenClusterIds() -> Set<String> {
        Set(hiddenClusters().map(\.id))
    }

    // MARK: - Blocked users

    // The existing list covers this device. Signed-in activity stays with
    // that account, even while boards change scope or the user signs out.
    private func blockKey(_ owner: String?) -> String {
        guard let owner else { return Self.blockedKey }
        return "\(Self.blockedKey)_\(sha256(owner))"
    }

    func blockedUsers(owner: String? = nil) -> [BlockedUser] {
        // Earlier versions also wrote a synthetic player for a hidden answer.
        // The hidden list remains authoritative, even after an explicit unhide.
        let rows: [BlockedUser] = readJson(blockKey(owner))
        return rows.filter { !$0.user_id.hasPrefix("contributor:") }
    }

    func addBlockedUser(userId: String, handle: String?, owner: String? = nil) {
        var list = blockedUsers(owner: owner)
        guard !list.contains(where: { $0.user_id == userId }) else { return }
        list.insert(BlockedUser(user_id: userId, handle: handle, blocked_at: Self.nowMs()), at: 0)
        writeJson(blockKey(owner), list)
    }

    func confirmBlock(userId: String, owner: String) {
        var local = blockedUsers(owner: owner)
        guard let index = local.firstIndex(where: { $0.user_id == userId }) else { return }
        local[index].confirmedOnServer = true
        writeJson(blockKey(owner), local)
    }

    /// A complete server list can clear an account block removed elsewhere.
    /// Preserve offline-only rows and changes made while the GET was in flight.
    func reconcileBlocks(owner: String, before: [BlockedUser], serverIDs: Set<String>) -> [BlockedUser] {
        let local = blockedUsers(owner: owner)
        guard local == before else { return local }
        let updated = local.compactMap { row -> BlockedUser? in
            if !serverIDs.contains(row.user_id) {
                return row.confirmedOnServer == true ? nil : row
            }
            var confirmed = row
            confirmed.confirmedOnServer = true
            return confirmed
        }
        if updated != local { writeJson(blockKey(owner), updated) }
        return updated
    }

    func removeBlockedUser(userId: String, owner: String? = nil) {
        writeJson(blockKey(owner), blockedUsers(owner: owner).filter { $0.user_id != userId })
    }

    func clearAccountBlocks(owner: String) {
        defaults.removeObject(forKey: blockKey(owner))
    }

    func blockedUserIds(owner: String? = nil) -> Set<String> {
        var ids = Set(blockedUsers().map(\.user_id))
        if let owner { ids.formUnion(blockedUsers(owner: owner).map(\.user_id)) }
        return ids
    }

    // MARK: - JSON plumbing

    private static func nowMs() -> Int {
        Int(Date().timeIntervalSince1970 * 1000)
    }

    /// Corrupt/missing/non-array JSON degrades to an empty list, never throws.
    private func readJson<T: Decodable>(_ key: String) -> [T] {
        guard let raw = defaults.string(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([T].self, from: Data(raw.utf8))) ?? []
    }

    private func writeJson<T: Encodable>(_ key: String, _ list: [T]) {
        guard let data = try? JSONEncoder().encode(list),
              let raw = String(data: data, encoding: .utf8) else { return }
        defaults.set(raw, forKey: key)
    }
}
