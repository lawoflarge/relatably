import Foundation

enum VoteTokenError: Error {
    case unavailable
}

/// New installs use a random identifier scoped to this app's Keychain.
/// Existing identifiers must remain stable so guests can manage earlier votes.
struct DeviceTokenProvider: Sendable {
    static let key = "relatably.device_token"
    private static let access = NSLock()
    private static let temporary = "anon-" + UUID().uuidString.lowercased()

    private let store: StringStore
    private let makeToken: @Sendable () -> String

    init(
        store: StringStore = KeychainStore(),
        makeToken: @escaping @Sendable () -> String = { "anon-" + UUID().uuidString.lowercased() }
    ) {
        self.store = store
        self.makeToken = makeToken
    }

    /// Reports can proceed without persistent ownership. Votes cannot.
    func deviceToken() -> String {
        (try? durableToken()) ?? Self.temporary
    }

    /// A signed-in lookup or deletion can rely on the account alone.
    func ownershipToken(for owner: VoteOwner) throws -> String? {
        if owner.userID != nil { return try? durableToken() }
        return try durableToken()
    }

    func durableToken() throws -> String {
        // Several tabs may race to initialize the same installation.
        Self.access.lock()
        defer { Self.access.unlock() }
        do {
            if let cached = try store.get(Self.key) {
                guard !cached.isEmpty else { throw VoteTokenError.unavailable }
                return cached
            }
            let token = makeToken()
            try store.set(Self.key, token)
            guard !token.isEmpty, try store.get(Self.key) == token else { throw VoteTokenError.unavailable }
            return token
        } catch {
            // A failed read is not a missing item. Never overwrite an inaccessible token.
            throw VoteTokenError.unavailable
        }
    }
}
