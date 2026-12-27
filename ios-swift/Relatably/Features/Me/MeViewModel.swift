import Foundation
import StoreReviewSupport

// The API is bound to the signed-in user before each request.
protocol MeAPI {
    func deleteAccount() async throws
    func fetchBlockedUsers() async throws -> [BlockedUser]
    func unblockUser(targetUserId: String) async throws
}

extension APIClient: MeAPI {}

extension BlockedUser {
    var displayName: String {
        if let name = handle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty, name != user_id { return name }
        guard blocked_at > 0 else { return String(localized: "Unnamed player") }
        let date = Date(timeIntervalSince1970: Double(blocked_at) / 1000)
        return String(localized: "Player blocked \(date.formatted(date: .abbreviated, time: .shortened))")
    }
}

// MARK: - MeViewModel

@MainActor
final class MeViewModel: ObservableObject {

    /// One of the RN `Alert.alert(title, message)` follow-ups (single OK).
    struct MeAlert: Equatable {
        let title: String
        let message: String
    }

    // MARK: Settings and support

    static let supportEmail = "levin.schwab@gmx.de"

    /// TosGate precedent: legal links pin the PRODUCTION base — RN's
    /// `EXPO_PUBLIC_API_URL` was never set, so the fallback is the effective
    /// value, and a debug `-apiBaseURL` override must not leak into them.
    static let tosURL = "\(APIClient.productionBaseURL)/tos"
    static let privacyURL = "\(APIClient.productionBaseURL)/privacy"

    static let contactMailtoURL =
        "mailto:\(supportEmail)?subject=\(encodeURIComponent(String(localized: "Relatably support")))"
    static let reportMailtoURL = "mailto:\(supportEmail)"
        + "?subject=\(encodeURIComponent(String(localized: "Report inappropriate content / abusive user on Relatably")))"
        + "&body=\(encodeURIComponent(String(localized: "Please describe what you'd like to report. We respond within 24 hours.") + "\n\n"))"

    static let signOutConfirmTitle = String(localized: "Sign out?")
    static let signOutConfirmMessage =
        String(localized: "Your device will go back to anonymous mode. Your data on the server stays put.")
    static let deleteConfirmTitle = String(localized: "Delete your account?")
    static let deleteConfirmMessage =
        String(localized: "Your profile, scores and friendships will be deleted permanently. Anonymous answer totals may remain. We'll ask Apple to disconnect Relatably.")
    static let mailUnavailableTitle = String(localized: "Mail unavailable")
    static let mailUnavailableMessage =
        String(localized: "Please email \(supportEmail) from any email app. We respond within 24 hours.")
    static let signedOutHint =
        String(localized: "You're playing anonymously. Sign in with Apple in Friends to manage your account.")
    static var footerText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return "© 2026 Levin Schwab" + (version.map { " · v\($0)" } ?? "")
    }

    // MARK: Published state (RN useState set, §3.2)

    /// Newest-first (the store unshifts on hide/block).
    @Published private(set) var hidden: [HiddenCluster] = []
    @Published private(set) var blocked: [BlockedUser] = []
    @Published private(set) var accountID: String?
    @Published private(set) var accountBlocks: [BlockedUser] = []
    @Published private(set) var loadingBlocks = false
    @Published private(set) var blockLoadFailed = false
    @Published private(set) var unblockingID: String?
    private var blockGeneration = 0

    var isSignedIn: Bool { accountID != nil }
    /// Gates the Delete-account row ("Deleting…", disabled) during the flow.
    @Published private(set) var busy = false
    @Published private var appleStep: AppleRevocation?
    @Published var confirmManualDeletion = false
    @Published var alert: MeAlert?

    var deleteRowLabel: String {
        guard busy else { return String(localized: "Delete account") }
        return appleStep == nil ? String(localized: "Checking Apple…") : String(localized: "Deleting…")
    }

    // MARK: Dependencies

    private let store: HiddenContentStore
    private let makeAPI: (String) -> MeAPI
    private let currentUserID: @MainActor () -> String?
    private let revokeApple: @MainActor (String) async throws -> AppleRevocation
    private let performSignOut: () throws -> Void
    private let resetReviewProgress: @MainActor @Sendable () -> Void

    /// nonisolated so `MeViewModel.live()` can be a default argument of a
    /// (nonisolated) View initializer; only assigns stored properties.
    nonisolated init(
        store: HiddenContentStore,
        makeAPI: @escaping (String) -> MeAPI,
        currentUserID: @escaping @MainActor () -> String?,
        revokeApple: @escaping @MainActor (String) async throws -> AppleRevocation,
        signOut: @escaping () throws -> Void,
        resetReviewProgress: @escaping @MainActor @Sendable () -> Void = { ReviewOpportunity.resetProgress() }
    ) {
        self.store = store
        self.makeAPI = makeAPI
        self.currentUserID = currentUserID
        self.revokeApple = revokeApple
        self.performSignOut = signOut
        self.resetReviewProgress = resetReviewProgress
    }

    // MARK: - List loading (§3.2 mount effect + keep-alive focus refresh)

    private var hasBooted = false

    /// RN loads the lists once in a mount effect. Expo-router tabs mount
    /// lazily, so the RN lists were fresh as of the FIRST focus of the ME
    /// tab; our keep-alive shell builds the tab at launch, so the shell also
    /// re-`refresh()`es on every switch INTO the tab — without that the
    /// launch-time snapshot would go stale the moment the user hides
    /// something, which is strictly worse than RN and breaks the App-Review
    /// walkthrough (hide on Today → verify under ME).
    func bootIfNeeded() {
        guard !hasBooted else { return }
        hasBooted = true
        refresh()
    }

    /// Re-read both lists from the store (synchronous UserDefaults reads).
    func refresh() {
        hidden = store.hiddenClusters()
        blocked = store.blockedUsers()
    }

    // MARK: - Undo actions (§3.2 — store write, then filter the local list)

    func unhide(id: String) {
        store.unhideCluster(id: id)
        hidden = hidden.filter { $0.id != id }
    }

    func unblockOnDevice(userId: String) {
        store.removeBlockedUser(userId: userId)
        blocked = blocked.filter { $0.user_id != userId }
    }

    // MARK: - Account blocks

    func selectAccount(_ id: String?) {
        guard id != accountID else { return }
        blockGeneration += 1
        accountBlocks = []
        accountID = id
        cancelManualDeletion()
        unblockingID = nil
        blockLoadFailed = false
        loadingBlocks = false
    }

    func loadAccountBlocks() async {
        guard let owner = accountID, unblockingID == nil, !busy else { return }
        blockGeneration += 1
        let request = blockGeneration
        loadingBlocks = true
        blockLoadFailed = false
        defer { if request == blockGeneration { loadingBlocks = false } }

        // Include locally enforced blocks even when the original POST failed.
        // Handles are only available on the device where the block originated.
        var local = store.blockedUsers(owner: owner)
        var byID: [String: BlockedUser] = [:]
        do {
            let remote = try await makeAPI(owner).fetchBlockedUsers()
            guard request == blockGeneration, !Task.isCancelled else { return }
            for row in remote { byID[row.user_id] = row }
            local = store.reconcileBlocks(owner: owner, before: local, serverIDs: Set(byID.keys))
        } catch {
            guard request == blockGeneration, !Task.isCancelled else { return }
            blockLoadFailed = true
            for row in accountBlocks { byID[row.user_id] = row }
        }
        for row in local { byID[row.user_id] = row }
        accountBlocks = byID.values.sorted {
            if $0.blocked_at == $1.blocked_at { return $0.user_id < $1.user_id }
            return $0.blocked_at > $1.blocked_at
        }
    }

    func unblockAccount(userId: String, owner: String) async {
        guard accountID == owner, currentUserID() == owner, unblockingID == nil, !loadingBlocks, !busy,
              accountBlocks.contains(where: { $0.user_id == userId }) else { return }
        let request = blockGeneration
        unblockingID = userId
        defer { if request == blockGeneration { unblockingID = nil } }
        do {
            try await makeAPI(owner).unblockUser(targetUserId: userId)
            guard request == blockGeneration else { return }
            store.removeBlockedUser(userId: userId, owner: owner)
            accountBlocks.removeAll { $0.user_id == userId }
        } catch {
            guard request == blockGeneration else { return }
            alert = MeAlert(
                title: String(localized: "Couldn't confirm the unblock"),
                message: String(localized: "We kept the block here. Tap the player to try again.")
            )
        }
    }

    // MARK: - Sign out (confirm alert lives in the view; §3.1 alert 4/5)

    /// No success alert — the auth listener flips `isSignedIn` and the
    /// ACCOUNT card collapses to the anonymous hint.
    func signOutConfirmed() {
        do {
            try performSignOut()
            selectAccount(nil)
            resetReviewProgress()
        } catch {
            alert = MeAlert(title: String(localized: "Couldn't sign out"), message: String(localized: "Please try again or contact support."))
        }
    }

    // MARK: - Delete account (§3.2 — order is load-bearing)

    func cancelManualDeletion() {
        appleStep = nil
        confirmManualDeletion = false
    }

    /// Pin the confirmation and the Apple sheet to the same account. If the
    /// server needs a retry, avoid asking Apple twice in this sign-in session.
    func deleteAccountConfirmed(owner: String, manualConfirmed: Bool = false) async {
        guard accountID == owner, currentUserID() == owner, unblockingID == nil, !busy, !Task.isCancelled else { return }
        busy = true
        defer { busy = false }

        if manualConfirmed {
            guard appleStep == .manualRemovalNeeded else { return }
            confirmManualDeletion = false
        } else if appleStep != .revoked {
            do {
                let step = try await revokeApple(owner)
                guard accountID == owner, currentUserID() == owner, !Task.isCancelled else { return }
                appleStep = step
                if step == .manualRemovalNeeded {
                    confirmManualDeletion = true
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                guard accountID == owner else { return }
                alert = MeAlert(
                    title: String(localized: "Couldn't verify your Apple Account"),
                    message: String(localized: "Check that you're using the same Apple Account you used for Relatably and try again.")
                )
                return
            }
        }

        let manual = appleStep == .manualRemovalNeeded
        do {
            try await makeAPI(owner).deleteAccount()
        } catch {
            guard accountID == owner else { return }
            if manual { appleStep = nil }
            let retry = String(localized: "Try Delete account again in Me or contact support.")
            alert = MeAlert(
                title: String(localized: "Couldn't confirm deletion"),
                message: manual ? retry : String(localized: "Apple access was disconnected. \(retry)")
            )
            return
        }

        store.clearAccountBlocks(owner: owner)
        // The auth listener can observe server deletion before the response.
        // Never sign out a different player or show them this confirmation.
        let current = currentUserID()
        guard accountID == owner || accountID == nil, current == owner || current == nil else { return }
        resetReviewProgress()
        blockGeneration += 1
        accountBlocks = []
        loadingBlocks = false
        blockLoadFailed = false
        var message = String(localized: "Your Relatably account was deleted.")
        do {
            if current == owner { try performSignOut() }
            selectAccount(nil)
        } catch {
            message += "\n" + String(localized: "We couldn't sign you out on this device. Try Sign out in Me.")
        }
        if manual {
            message += "\n" + String(localized: "To disconnect Apple access, open Settings → your name → Sign in with Apple → Relatably → Delete.")
        }
        alert = MeAlert(title: String(localized: "Account deleted"), message: message)
    }

    // MARK: - encodeURIComponent (JS semantics, for byte-exact mailto URLs)

    /// JS `encodeURIComponent` unescaped set: A–Z a–z 0–9 - _ . ! ~ * ' ( )
    /// — notably the apostrophe stays raw and "/" becomes %2F.
    private static let encodeURIComponentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
    )

    static func encodeURIComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: encodeURIComponentAllowed) ?? value
    }
}

// MARK: - Production wiring

extension MeViewModel {
    /// Real dependencies: UserDefaults-backed hidden/blocked lists, APIClient
    /// with the Firebase ID-token provider, Firebase sign-out.
    nonisolated static func live() -> MeViewModel {
        MeViewModel(
            store: HiddenContentStore(),
            makeAPI: { APIClient.forSocialAccount($0) },
            currentUserID: { AuthService.shared.currentUserID },
            revokeApple: { try await AuthService.shared.revokeAppleAccess(for: $0) },
            signOut: { try AuthService.shared.signOut() }
        )
    }
}
