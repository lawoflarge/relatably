import Foundation

/// Port of `src/lib/eulaStore.ts` + the TosGate read semantics
/// (tosgate-eula.md §5/§6). Keychain key `tos_accepted_version` holds the
/// accepted version as a plain string (no JSON wrapper); acceptance is
/// exact-string equality against `currentTosVersion` — nil, an older
/// version, or garbage all read as NOT accepted (gate shows again).
struct EulaStore {

    static let key = "tos_accepted_version"

    /// Bump when publishing a material change to the terms; users will be
    /// re-prompted to accept the new version on next launch.
    static let currentTosVersion = "2026-06-07"

    let store: StringStore

    init(store: StringStore = KeychainStore()) {
        self.store = store
    }

    /// Require a readable, matching acceptance before showing community content.
    func hasAcceptedTos() -> Bool {
        (try? store.get(Self.key)) == Self.currentTosVersion
    }

    /// Overwrites with the current version. Parity with RN: the write is NOT
    /// error-swallowed there (awaited un-caught — a failed write keeps the
    /// gate up), so errors propagate and the caller (TosGate) decides.
    func recordAcceptance() throws {
        try store.set(Self.key, Self.currentTosVersion)
    }
}
