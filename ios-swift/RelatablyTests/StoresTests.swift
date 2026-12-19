import XCTest
@testable import Relatably

// MARK: - Test doubles

/// In-memory StringStore: records every key passed to `get` so tests can
/// assert byte-exact key usage (core-libs.md §9.3 "reads key interstitial_seen_q-1").
final class InMemoryStringStore: StringStore, @unchecked Sendable {
    private(set) var storage: [String: String] = [:]
    private(set) var getKeys: [String] = []

    func get(_ key: String) throws -> String? {
        getKeys.append(key)
        return storage[key]
    }

    func set(_ key: String, _ value: String) {
        storage[key] = value
    }

    func preload(_ key: String, _ value: String) {
        storage[key] = value
    }
}

/// Simulate unavailable secure storage for both reads and writes.
struct ThrowingStringStore: StringStore {
    struct StoreError: Error {}
    func get(_ key: String) throws -> String? { throw StoreError() }
    func set(_ key: String, _ value: String) throws { throw StoreError() }
}

/// Tests toggle these failures between calls on one thread.
final class RecoverableTokenStore: StringStore, @unchecked Sendable {
    var stored: String?
    var locked = false
    var writeFails = false
    var dropsWrites = false
    private(set) var writes = 0

    func get(_ key: String) throws -> String? {
        if locked { throw ThrowingStringStore.StoreError() }
        return stored
    }

    func set(_ key: String, _ value: String) throws {
        writes += 1
        if writeFails { throw ThrowingStringStore.StoreError() }
        if !dropsWrites { stored = value }
    }
}

final class StoresTests: XCTestCase {
    func testMalformedKeychainDataCannotBeMistakenForAnAbsentItem() throws {
        XCTAssertThrowsError(try KeychainStore.decode(nil))
        XCTAssertThrowsError(try KeychainStore.decode("wrong type" as NSString))
        XCTAssertThrowsError(try KeychainStore.decode(Data([0xff]) as NSData))
        XCTAssertEqual(try KeychainStore.decode(Data("saved".utf8) as NSData), "saved")
    }


    // MARK: - Isolated UserDefaults per test

    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "StoresTests-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    // MARK: - Byte-exact keys / constants

    func testConstantsAreByteExact() {
        XCTAssertEqual(DeviceTokenProvider.key, "relatably.device_token")
        XCTAssertEqual(RevealStore.prefix, "reveal_seen_")
        XCTAssertEqual(InterstitialGate.prefix, "interstitial_seen_")
        XCTAssertEqual(EulaStore.key, "tos_accepted_version")
        XCTAssertEqual(EulaStore.currentTosVersion, "2026-06-07")
        XCTAssertEqual(HiddenContentStore.hiddenKey, "ugc_hidden_clusters_v1")
        XCTAssertEqual(HiddenContentStore.blockedKey, "ugc_blocked_users_v1")
    }

    // MARK: - InterstitialGate (§9.3)

    func testInterstitialEmptyStoreAllowsAdViaExactKey() {
        let store = InMemoryStringStore()
        let gate = InterstitialGate(store: store)
        XCTAssertTrue(gate.canShowInterstitialFor("q-1"))
        XCTAssertEqual(store.getKeys, ["interstitial_seen_q-1"])
    }

    func testInterstitialStoredOneBlocksAd() {
        let store = InMemoryStringStore()
        store.preload("interstitial_seen_q-1", "1")
        XCTAssertFalse(InterstitialGate(store: store).canShowInterstitialFor("q-1"))
    }

    func testInterstitialReservationWritesExactKeyAndValueOnlyOnce() {
        let store = InMemoryStringStore()
        let gate = InterstitialGate(store: store)
        XCTAssertTrue(gate.reserveInterstitialFor("q-1"))
        XCTAssertFalse(gate.reserveInterstitialFor("q-1"))
        XCTAssertEqual(store.storage, ["interstitial_seen_q-1": "1"])
    }

    func testInterstitialValueMustBeLiterallyOne() {
        for bad in ["true", "0", "", "1 ", "yes"] {
            let store = InMemoryStringStore()
            store.preload("interstitial_seen_q-1", bad)
            XCTAssertTrue(
                InterstitialGate(store: store).canShowInterstitialFor("q-1"),
                "value \(String(reflecting: bad)) is not a recorded presentation"
            )
        }
    }

    // MARK: - RevealStore (§9.3)

    func testRevealNeverMarkedIsFalse() {
        let store = InMemoryStringStore()
        XCTAssertFalse(RevealStore(store: store).hasSeenReveal("q-1"))
        XCTAssertEqual(store.getKeys, ["reveal_seen_q-1"])
    }

    func testRevealMarkedIsTrueAndWritesExactKeyAndValue() {
        let store = InMemoryStringStore()
        let reveal = RevealStore(store: store)
        reveal.markRevealSeen("q-1")
        XCTAssertEqual(store.storage, ["reveal_seen_q-1": "1"])
        XCTAssertTrue(reveal.hasSeenReveal("q-1"))
    }

    func testRevealPerQuestionIsolation() {
        let store = InMemoryStringStore()
        let reveal = RevealStore(store: store)
        reveal.markRevealSeen("q-1")
        XCTAssertFalse(reveal.hasSeenReveal("q-2"))
    }

    // MARK: - DeviceToken (core-libs.md §3)

    func testLegacyDeviceTokenRemainsUnchanged() {
        let store = InMemoryStringStore()
        let oldToken = UUID().uuidString
        store.preload(DeviceTokenProvider.key, oldToken)
        let provider = DeviceTokenProvider(store: store, makeToken: {
            XCTFail("No new token should be issued for an existing installation")
            return "unused"
        })
        XCTAssertEqual(provider.deviceToken(), oldToken)
        XCTAssertEqual(store.storage[DeviceTokenProvider.key], oldToken)
    }

    func testNewInstallUsesItsOwnPersistedRandomIdentifier() {
        let store = InMemoryStringStore()
        let first = DeviceTokenProvider(store: store).deviceToken()
        XCTAssertTrue(first.hasPrefix("anon-"))
        XCTAssertNotNil(UUID(uuidString: String(first.dropFirst(5))))
        XCTAssertEqual(store.storage[DeviceTokenProvider.key], first)
        XCTAssertEqual(DeviceTokenProvider(store: store).deviceToken(), first)
        XCTAssertNotEqual(DeviceTokenProvider(store: InMemoryStringStore()).deviceToken(), first)
    }

    func testUnavailableKeychainCannotReplaceAnExistingToken() {
        struct Locked: StringStore {
            func get(_ key: String) throws -> String? { throw ThrowingStringStore.StoreError() }
            func set(_ key: String, _ value: String) { XCTFail("Unable to read the existing item") }
        }
        let first = DeviceTokenProvider(store: Locked()).deviceToken()
        XCTAssertTrue(first.hasPrefix("anon-"))
        XCTAssertEqual(DeviceTokenProvider(store: Locked()).deviceToken(), first)
    }

    func testGuestTokenCannotBypassLockedStorageOrOverwriteExistingToken() throws {
        let store = RecoverableTokenStore()
        store.stored = "existing"
        store.locked = true
        let provider = DeviceTokenProvider(store: store)
        XCTAssertThrowsError(try provider.ownershipToken(for: VoteOwner(userID: nil)))
        XCTAssertNil(try provider.ownershipToken(for: VoteOwner(userID: "player")))
        XCTAssertEqual(store.writes, 0)
        store.locked = false
        XCTAssertEqual(try provider.durableToken(), "existing")
        XCTAssertEqual(store.writes, 0)
    }

    func testGuestTokenRequiresSuccessfulWriteAndReadback() throws {
        let store = RecoverableTokenStore()
        let provider = DeviceTokenProvider(store: store)
        store.writeFails = true
        XCTAssertThrowsError(try provider.durableToken())
        store.writeFails = false
        store.dropsWrites = true
        XCTAssertThrowsError(try provider.durableToken())
        XCTAssertNil(store.stored)
        store.dropsWrites = false
        let token = try provider.durableToken()
        XCTAssertEqual(store.stored, token)
        XCTAssertEqual(try DeviceTokenProvider(store: store).durableToken(), token)
    }

    func testConcurrentFirstUseCreatesOneStableTokenForAllTabs() {
        let shared = InMemoryStringStore()
        DispatchQueue.concurrentPerform(iterations: 12) { _ in
            let provider = DeviceTokenProvider(store: shared)
            let first = provider.deviceToken()
            XCTAssertEqual(first, provider.deviceToken())
        }
        XCTAssertEqual(shared.storage.count, 1)
    }

    // MARK: - EulaStore (tosgate-eula.md §6)

    func testEulaNeverSetIsNotAccepted() {
        XCTAssertFalse(EulaStore(store: InMemoryStringStore()).hasAcceptedTos())
    }

    func testEulaExactVersionIsAccepted() {
        let store = InMemoryStringStore()
        store.preload("tos_accepted_version", "2026-06-07")
        XCTAssertTrue(EulaStore(store: store).hasAcceptedTos())
    }

    func testEulaOldVersionIsNotAccepted() {
        let store = InMemoryStringStore()
        store.preload("tos_accepted_version", "2026-06-06")
        XCTAssertFalse(EulaStore(store: store).hasAcceptedTos())
    }

    func testEulaEmptyStringIsNotAccepted() {
        let store = InMemoryStringStore()
        store.preload("tos_accepted_version", "")
        XCTAssertFalse(EulaStore(store: store).hasAcceptedTos())
    }

    func testEulaReadAndWriteErrorsKeepGateClosed() {
        let eula = EulaStore(store: ThrowingStringStore())
        XCTAssertFalse(eula.hasAcceptedTos())
        XCTAssertThrowsError(try eula.recordAcceptance())
        XCTAssertFalse(eula.hasAcceptedTos())
    }

    func testRecordAcceptanceWritesExactKeyAndValue() throws {
        let store = InMemoryStringStore()
        let eula = EulaStore(store: store)
        try eula.recordAcceptance()
        XCTAssertEqual(store.storage, ["tos_accepted_version": "2026-06-07"])
        XCTAssertTrue(eula.hasAcceptedTos())
    }

    // MARK: - HiddenContentStore (§9.4)

    func testFreshStoreIsEmpty() {
        let store = HiddenContentStore(defaults: defaults)
        XCTAssertEqual(store.hiddenClusters(), [])
        XCTAssertEqual(store.hiddenClusterIds(), [])
        XCTAssertEqual(store.blockedUsers(), [])
        XCTAssertEqual(store.blockedUserIds(), [])
    }

    func testHideClusterStoresFieldsWithMsEpochNumber() throws {
        let store = HiddenContentStore(defaults: defaults)
        let before = Int(Date().timeIntervalSince1970 * 1000)
        store.hideCluster(id: "c1", text: "AI")
        let after = Int(Date().timeIntervalSince1970 * 1000)

        let list = store.hiddenClusters()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].id, "c1")
        XCTAssertEqual(list[0].text, "AI")
        XCTAssertGreaterThanOrEqual(list[0].hidden_at, before)
        XCTAssertLessThanOrEqual(list[0].hidden_at, after)

        // hidden_at must be a JSON NUMBER (ms epoch), never a string.
        let raw = try XCTUnwrap(defaults.string(forKey: "ugc_hidden_clusters_v1"))
        let parsed = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]]
        )
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0]["id"] as? String, "c1")
        XCTAssertEqual(parsed[0]["text"] as? String, "AI")
        let hiddenAt = try XCTUnwrap(parsed[0]["hidden_at"] as? NSNumber)
        XCTAssertGreaterThan(hiddenAt.int64Value, 1_700_000_000_000, "hidden_at must be ms epoch")
    }

    func testHideClusterIsIdempotent() {
        let store = HiddenContentStore(defaults: defaults)
        store.hideCluster(id: "c1", text: "AI")
        store.hideCluster(id: "c1", text: "AI again")
        let list = store.hiddenClusters()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].text, "AI", "first write wins")
    }

    func testHiddenClusterIdsSet() {
        let store = HiddenContentStore(defaults: defaults)
        store.hideCluster(id: "c1", text: "AI")
        store.hideCluster(id: "c2", text: "Bitcoin")
        let ids = store.hiddenClusterIds()
        XCTAssertTrue(ids.contains("c1"))
        XCTAssertTrue(ids.contains("c2"))
        XCTAssertFalse(ids.contains("c3"))
    }

    func testUnhideCluster() {
        let store = HiddenContentStore(defaults: defaults)
        store.hideCluster(id: "c1", text: "AI")
        store.hideCluster(id: "c2", text: "Bitcoin")
        store.unhideCluster(id: "c1")
        XCTAssertEqual(store.hiddenClusterIds(), ["c2"])
    }

    func testNewestFirstInsertOrder() {
        let store = HiddenContentStore(defaults: defaults)
        store.hideCluster(id: "c1", text: "AI")
        store.hideCluster(id: "c2", text: "Bitcoin")
        XCTAssertEqual(store.hiddenClusters().map(\.id), ["c2", "c1"], "unshift: newest first")

        store.addBlockedUser(userId: "u1", handle: "alice")
        store.addBlockedUser(userId: "u2", handle: "bob")
        XCTAssertEqual(store.blockedUsers().map(\.user_id), ["u2", "u1"], "unshift: newest first")
    }

    func testAddBlockedUserStoresFields() {
        let store = HiddenContentStore(defaults: defaults)
        store.addBlockedUser(userId: "u1", handle: "alice")
        let list = store.blockedUsers()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].user_id, "u1")
        XCTAssertEqual(list[0].handle, "alice")
        XCTAssertGreaterThan(list[0].blocked_at, 1_700_000_000_000, "blocked_at must be ms epoch number")
    }

    func testNullHandleStoredAsJSONNull() throws {
        let store = HiddenContentStore(defaults: defaults)
        store.addBlockedUser(userId: "u1", handle: nil)
        XCTAssertEqual(store.blockedUsers()[0].handle, nil)

        // The RN app wrote an explicit JSON null; the ME tab renders the field.
        let raw = try XCTUnwrap(defaults.string(forKey: "ugc_blocked_users_v1"))
        let parsed = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [[String: Any]]
        )
        XCTAssertTrue(parsed[0].keys.contains("handle"), "handle key must be present")
        XCTAssertTrue(parsed[0]["handle"] is NSNull, "handle must be JSON null, not omitted")
    }

    func testAddBlockedUserIsIdempotent() {
        let store = HiddenContentStore(defaults: defaults)
        store.addBlockedUser(userId: "u1", handle: "alice")
        store.addBlockedUser(userId: "u1", handle: "impostor")
        let list = store.blockedUsers()
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].handle, "alice", "first write wins")
    }

    func testRemoveBlockedUser() {
        let store = HiddenContentStore(defaults: defaults)
        store.addBlockedUser(userId: "u1", handle: "alice")
        store.addBlockedUser(userId: "u2", handle: nil)
        store.removeBlockedUser(userId: "u1")
        XCTAssertEqual(store.blockedUserIds(), ["u2"])
    }

    func testBlocksApplyToTheRightAccountAndHonorDeviceHides() {
        let store = HiddenContentStore(defaults: defaults)
        store.addBlockedUser(userId: "local", handle: nil)
        store.addBlockedUser(userId: "p1", handle: "player", owner: "ownerA")
        store.addBlockedUser(userId: "p2", handle: nil, owner: "ownerB")
        XCTAssertEqual(store.blockedUserIds(owner: "ownerA"), ["local", "p1"])
        XCTAssertEqual(store.blockedUserIds(owner: "ownerB"), ["local", "p2"])
        XCTAssertEqual(store.blockedUserIds(), ["local"])
        XCTAssertEqual(store.blockedUsers(owner: "ownerA").map(\.user_id), ["p1"])
        XCTAssertNil(defaults.string(forKey: "\(HiddenContentStore.blockedKey)_ownerA"))
        store.clearAccountBlocks(owner: "ownerA")
        XCTAssertEqual(store.blockedUserIds(owner: "ownerA"), ["local"])
        XCTAssertEqual(store.blockedUserIds(owner: "ownerB"), ["local", "p2"])
    }

    func testServerSnapshotNeverDiscardsConcurrentBlockChanges() {
        let store = HiddenContentStore(defaults: defaults)
        store.addBlockedUser(userId: "p1", handle: "player", owner: "owner")
        let before = store.blockedUsers(owner: "owner")
        store.confirmBlock(userId: "p1", owner: "owner")
        _ = store.reconcileBlocks(owner: "owner", before: before, serverIDs: [])
        XCTAssertEqual(store.blockedUserIds(owner: "owner"), ["p1"])
    }

    func testLegacyContributorMarkersNeverBecomePlayerBlocks() {
        let store = HiddenContentStore(defaults: defaults)
        store.hideCluster(id: "c1", text: "AI")
        store.addBlockedUser(userId: "u1", handle: "player")
        store.addBlockedUser(userId: "contributor:c1", handle: "AI")
        XCTAssertEqual(store.blockedUserIds(), ["u1"])
        XCTAssertEqual(store.hiddenClusterIds(), ["c1"])

        store.unhideCluster(id: "c1")
        let reloaded = HiddenContentStore(defaults: defaults)
        XCTAssertTrue(reloaded.hiddenClusters().isEmpty)
        XCTAssertEqual(reloaded.blockedUserIds(), ["u1"])
    }

    func testCorruptJSONReadsAsEmpty() {
        let store = HiddenContentStore(defaults: defaults)

        defaults.set("{not json at all", forKey: "ugc_hidden_clusters_v1")
        defaults.set("{not json at all", forKey: "ugc_blocked_users_v1")
        XCTAssertEqual(store.hiddenClusters(), [])
        XCTAssertEqual(store.blockedUsers(), [])

        // Valid JSON but not an array must also degrade to empty.
        defaults.set(#"{"a":1}"#, forKey: "ugc_hidden_clusters_v1")
        defaults.set(#"{"a":1}"#, forKey: "ugc_blocked_users_v1")
        XCTAssertEqual(store.hiddenClusters(), [])
        XCTAssertEqual(store.hiddenClusterIds(), [])
        XCTAssertEqual(store.blockedUsers(), [])
        XCTAssertEqual(store.blockedUserIds(), [])
    }

    func testStoreRecoversAfterCorruptJSON() {
        let store = HiddenContentStore(defaults: defaults)
        defaults.set("garbage", forKey: "ugc_hidden_clusters_v1")
        store.hideCluster(id: "c1", text: "AI")
        XCTAssertEqual(store.hiddenClusters().map(\.id), ["c1"])
    }
}
