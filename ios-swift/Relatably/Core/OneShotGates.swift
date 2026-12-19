import Foundation

// Port of `src/lib/revealStore.ts` + `src/lib/interstitialGate.ts`
// (core-libs.md §5): Keychain-backed per-question one-shot flags.
// Key format `reveal_seen_<questionId>` / `interstitial_seen_<questionId>`,
// value literally the string "1". A failed read can replay the reveal,
// but must never trigger another ad. The flags survive reinstalls.

/// Reveal animation played at most once per question.
struct RevealStore {

    static let prefix = "reveal_seen_"

    let store: StringStore

    init(store: StringStore = KeychainStore()) {
        self.store = store
    }

    func hasSeenReveal(_ questionId: String) -> Bool {
        (try? store.get(Self.prefix + questionId)) == "1"
    }

    func markRevealSeen(_ questionId: String) {
        try? store.set(Self.prefix + questionId, "1")
    }
}

/// Interstitial ad shown at most once per question.
struct InterstitialGate {

    static let prefix = "interstitial_seen_"

    let store: StringStore

    init(store: StringStore = KeychainStore()) {
        self.store = store
    }

    func canShowInterstitialFor(_ questionId: String) -> Bool {
        do {
            return try store.get(Self.prefix + questionId) != "1"
        } catch {
            return false
        }
    }

    /// Recheck after the asynchronous load and reserve before presenting.
    func reserveInterstitialFor(_ questionId: String) -> Bool {
        guard canShowInterstitialFor(questionId) else { return false }
        let key = Self.prefix + questionId
        do {
            try store.set(key, "1")
            return try store.get(key) == "1"
        } catch {
            return false
        }
    }

    func releaseFailedPresentationFor(_ questionId: String) {
        // A failed rollback safely leaves the question ineligible.
        try? store.set(Self.prefix + questionId, "0")
    }
}
