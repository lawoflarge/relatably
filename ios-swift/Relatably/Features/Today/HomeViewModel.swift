import Foundation

// Today-tab state machine — 1:1 port of ios/app/(tabs)/index.tsx per
// docs/superpowers/plans/rn-extraction/home-flow.md §2, plus the plan's
// 12 s boot watchdog (spec §8): THE fix for App Store rejection 2.1(a)
// ("couldn't progress past the initial loading screen"). No load path can
// leave the user stuck on .loading — the watchdog forces the .error card
// (with its RETRY button) if nothing resolved within the deadline.

// MARK: - HomeAPI

/// Slice of APIClient the Today feature needs — injectable for tests.
protocol HomeAPI {
    func fetchYesterday(deviceToken: String?, owner: VoteOwner) async throws -> Yesterday?
    func fetchTodayQuestion() async throws -> TodayQuestion
    func fetchCurrentVote(questionId: String, deviceToken: String?, owner: VoteOwner) async throws -> CurrentVote?
    func fetchArchive(cursor: String?) async throws -> ArchivePage
    func submitAnswer(_ request: SubmitRequest, owner: VoteOwner) async throws -> SubmitResponse
}

extension APIClient: HomeAPI {}

// MARK: - HomeViewModel

@MainActor
final class HomeViewModel: ObservableObject {

    enum Phase: Equatable {
        case loading
        case reveal(Yesterday)
        case hiddenReveal
        case question(TodayQuestion)
        case wordcloud(TodayQuestion)
        case noDrop
        case error
    }

    /// Production boot deadline (seconds). If the phase is still .loading when
    /// it fires, the VM forces .error so RETRY is always reachable (2.1a).
    static let defaultWatchdogInterval: TimeInterval = 12

    // MARK: Published state (RN useState set, §2)

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var isSubmitting = false
    @Published private(set) var checkingStorage = false
    @Published private(set) var isFinishingReveal = false
    /// Two-way bound to AnswerInput.
    @Published var text = ""
    /// Live Firestore snapshot (question + wordcloud phases).
    @Published private(set) var clusters: [WordcloudCluster] = []
    @Published private(set) var hiddenClusterIDs: Set<String> = []
    var visibleClusters: [WordcloudCluster] { clusters.filter { !hiddenClusterIDs.contains($0.id) } }
    /// Internal errors include server and retry sentinels. Only displayError is user-facing.
    @Published private(set) var errorMsg: String?
    /// True when the 404→archive fallback substituted a past question (§2.3).
    @Published private(set) var exploringPast = false
    /// Question render timestamp — dwell-gate anchor and dwell_ms base (§2.7).
    @Published private(set) var renderedAt = Date()

    /// Retained for Task 10 (wordcloud self-bubble + delete-own-answer).
    private(set) var selfClusterId: String?
    private(set) var selfSubmissionId: String?
    private(set) var submitResponse: SubmitResponse?
    private(set) var yesterday: Yesterday?
    private(set) var question: TodayQuestion?
    private(set) var attemptedInterstitial = false
    // Keep this on the daily session. Deleting and resubmitting must not earn another completion.
    var reviewState = WordcloudReviewState.waiting

    func hasLiveAnswerCloud(excluding hidden: Set<String>) -> Bool {
        guard case .wordcloud(let q) = phase, !exploringPast, q.id != DEMO_QUESTION.id,
              isCurrentAccount, errorMsg == nil, let result = submitResponse,
              result.submissionCount > 0, !result.submissionId.isEmpty,
              clusters.contains(where: { $0.id == result.clusterId && !hidden.contains($0.id) }) else { return false }
        return clusters.contains { cluster in
            cluster.count > 0 && cluster.id != result.clusterId && !hidden.contains(cluster.id)
        }
    }

    private static func realCluster(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix("demo-")
    }

    /// LiveCounter value: Σ submission_count over the snapshot (§2.5).
    var liveCount: Int { clusters.reduce(0) { $0 + $1.count } }
    var liveCountIsLowerBound: Bool { clusters.count >= FirestoreClusterSource.snapshotLimit }

    /// Task 11 inserts the post-reveal interstitial here. Runs AFTER
    /// markRevealSeen (so an ad crash can never replay the reveal, §2.6)
    /// and BEFORE loadQuestion.
    var postRevealHook: (@MainActor (String, @MainActor () -> Bool) async -> Bool)?
    private var revealAdTask: Task<Void, Never>?
    private var canOfferRevealAd = false

    let watchdogInterval: TimeInterval

    // MARK: Dependencies

    private let api: HomeAPI
    private let deviceTokenProvider: DeviceTokenProvider
    private let revealStore: RevealStore
    private let hiddenStore: HiddenContentStore
    private var originalReveal: Yesterday?
    private let clusterSource: ClusterLiveSource
    private let identityProvider: () -> String?
    private var accountID: String?
    var voteOwner: VoteOwner { VoteOwner(userID: accountID) }
    private var voteRevision = 0
    private var pendingSubmission: SubmitRequest?
    var isCurrentAccount: Bool { identityProvider() == accountID }
    static let signInError = "We couldn't verify your account. Try again or sign back in."
    static let storageError = "We couldn’t access this device’s voting ID. Unlock your iPhone and try again."
    static let signInMessage = String(localized: "We couldn't verify your account. Try again or sign back in.")
    static let storageMessage = String(localized: "We couldn’t access this device’s voting ID. Unlock your iPhone and try again.")

    var displayError: String? {
        guard let errorMsg else { return nil }
        switch errorMsg {
        case Self.signInError: return Self.signInMessage
        case Self.storageError: return Self.storageMessage
        case "Your previous vote was removed. Submit again to make a new vote.":
            return String(localized: "Your previous vote was removed. Submit again to make a new vote.")
        case "There's already a vote for this drop. Check your sign-in and try again.":
            return String(localized: "There's already a vote for this drop. Check your sign-in and try again.")
        case "that won't fly. try again.":
            return String(localized: "That answer doesn’t follow the rules. Try another one.")
        case "invalid request", "empty after normalization":
            return String(localized: "Check your answer and try again.")
        case "dwell too short", "rate limit exceeded":
            return String(localized: "Wait a moment before submitting again.")
        case "review unavailable. try again.", "vote unavailable":
            return String(localized: "Voting is temporarily unavailable. Please try again later.")
        default:
            if phase == .error { return nil }
            return String(localized: "Couldn't confirm your vote. Try again.")
        }
    }

    // MARK: Attempt bookkeeping (watchdog race safety)

    /// One boot/load attempt. `resolved` flips exactly once — whichever of
    /// {boot path, watchdog} gets there first wins; the loser is a no-op.
    /// A superseded attempt (retry started a new one) can never write phase
    /// because `currentAttempt` no longer points at it.
    private final class Attempt {
        var resolved = false
    }

    private var currentAttempt: Attempt?
    private var bootTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    /// RN questionInFlight ref (§2.3): fast CHECK AGAIN taps must not double-fetch.
    private var questionInFlight = false
    private var listenerHandle: ClusterListenerHandle?

    /// nonisolated so `HomeViewModel.live()` can be a default argument of a
    /// (nonisolated) View initializer; only assigns stored properties.
    nonisolated init(
        api: HomeAPI,
        deviceTokenProvider: DeviceTokenProvider,
        revealStore: RevealStore,
        clusterSource: ClusterLiveSource,
        hiddenStore: HiddenContentStore = HiddenContentStore(),
        identityProvider: @escaping () -> String? = { nil },
        watchdogInterval: TimeInterval = HomeViewModel.defaultWatchdogInterval
    ) {
        self.api = api
        self.deviceTokenProvider = deviceTokenProvider
        self.revealStore = revealStore
        self.clusterSource = clusterSource
        self.hiddenStore = hiddenStore
        self.identityProvider = identityProvider
        self.watchdogInterval = watchdogInterval
    }

    deinit {
        revealAdTask?.cancel()
        bootTask?.cancel()
        watchdogTask?.cancel()
        // listenerHandle stops itself on release (ClusterListenerHandle.deinit).
    }

    // MARK: - Boot (§2.2: deviceToken → fetchYesterday → reveal gate → loadQuestion)

    private var hasBooted = false

    /// View entry point (`.task`) — boots exactly once per VM lifetime, so a
    /// re-appearing kept-alive tab never re-runs the boot sequence.
    func bootIfNeeded() {
        guard !hasBooted else { return }
        boot()
    }

    /// Tabs stay mounted even while someone signs out or switches accounts in Me.
    func accountDidChange() {
        guard hasBooted, !isCurrentAccount else { return }
        boot()
    }

    private func revealKey(_ id: String) -> String {
        accountID.map { "\(sha256($0))_\(id)" } ?? id
    }

    /// Archive can hide a result and Me can unhide it without dismissing Today.
    /// Rebuild from the complete snapshot without requiring another server response.
    func refreshHiddenContent() {
        let hidden = hiddenStore.hiddenClusterIds()
        if hiddenClusterIDs != hidden { hiddenClusterIDs = hidden }
        guard isCurrentAccount, !isFinishingReveal, let originalReveal else { return }
        switch phase {
        case .reveal, .hiddenReveal:
            let visible = unseenReveal(originalReveal)
            guard visible != yesterday else { return }
            yesterday = visible
            phase = visible.map(Phase.reveal) ?? .hiddenReveal
        default:
            return
        }
    }

    private func unseenReveal(_ result: Yesterday?) -> Yesterday? {
        guard let result, result.id != DEMO_QUESTION.id, let own = result.selfClusterId,
              Self.realCluster(own), !revealStore.hasSeenReveal(revealKey(result.id)) else { return nil }
        let hidden = hiddenStore.hiddenClusterIds()
        let visible = result.topClusters.filter {
            $0.submissionCount > 0 && Self.realCluster($0.id) && !hidden.contains($0.id)
                && !$0.canonicalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.finalRank > 0
        }
        guard visible.contains(where: { $0.finalRank == 1 }) else { return nil }
        return Yesterday(id: result.id, text: result.text, topClusters: visible, selfClusterId: own)
    }

    /// Runs the boot sequence under the watchdog deadline. Re-runnable (RETRY).
    @discardableResult
    func boot() -> Task<Void, Never> {
        revealAdTask?.cancel()
        revealAdTask = nil
        hasBooted = true
        bootTask?.cancel()
        watchdogTask?.cancel()
        listenerHandle?.stop()
        listenerHandle = nil
        if !isCurrentAccount { pendingSubmission = nil }
        accountID = identityProvider()
        originalReveal = nil
        yesterday = nil
        question = nil
        text = ""
        clusters = []
        exploringPast = false
        isSubmitting = false
        checkingStorage = false
        isFinishingReveal = false
        selfClusterId = nil
        selfSubmissionId = nil
        submitResponse = nil
        attemptedInterstitial = false
        reviewState = .waiting
        // A stalled previous fetch may never return to clear this flag —
        // a fresh boot owns it now (its stale defer is generation-guarded).
        questionInFlight = false
        errorMsg = nil
        phase = .loading

        let attempt = Attempt()
        currentAttempt = attempt
        startWatchdog(attempt)

        let task = Task { [weak self] in
            guard let self, self.canResolve(attempt) else { return }
            do {
                let deviceToken = try self.deviceTokenProvider.ownershipToken(for: self.voteOwner)
                let result = try await self.api.fetchYesterday(deviceToken: deviceToken, owner: self.voteOwner)
                guard self.canResolve(attempt) else { return }
                if let y = self.unseenReveal(result) {
                    self.originalReveal = result
                    self.yesterday = y
                    self.resolve(attempt, to: .reveal(y))
                    return
                }
            } catch APIError.http(401) {
                guard self.canResolve(attempt) else { return }
                self.errorMsg = Self.signInError
                self.resolve(attempt, to: .error)
                return
            } catch {
                // A temporarily unavailable results feed needn't block a live vote.
            }
            guard self.canResolve(attempt) else { return }
            await self.loadQuestion(attempt: attempt)
        }
        bootTask = task
        return task
    }

    /// Error-card RETRY — re-runs the full boot (per the plan's Phase contract).
    @discardableResult
    func retry() -> Task<Void, Never> {
        boot()
    }

    /// Also recheck yesterday in case the previous drop has just closed.
    @discardableResult
    func checkAgain() -> Task<Void, Never> {
        guard !questionInFlight, phase != .loading else { return Task {} }
        return boot()
    }

    /// Retry the ownership read without submitting or clearing a draft.
    func retryStorage() async {
        guard errorMsg == Self.storageError, !checkingStorage, !isSubmitting,
              isCurrentAccount, !exploringPast, let question,
              (try? deviceTokenProvider.durableToken()) != nil else { return }
        checkingStorage = true
        let attempt = currentAttempt
        defer { if currentAttempt === attempt { checkingStorage = false } }
        if case .question = phase, text.isEmpty, pendingSubmission == nil {
            // A locked Keychain can also have suppressed yesterday's reveal.
            await boot().value
        } else {
            await refreshVote(for: question)
        }
    }

    func explorePast() {
        guard exploringPast, case .question(let q) = phase else { return }
        phase = .wordcloud(q)
    }

    /// The server owns the drop schedule. A quick background trip must not
    /// erase an in-progress draft or a confirmed vote for the same question.
    func refreshOnForeground() async {
        guard !Task.isCancelled else { return }
        guard isCurrentAccount else { accountDidChange(); return }
        guard !isSubmitting, !checkingStorage, !isFinishingReveal, phase != .loading else { return }
        let attempt = currentAttempt
        let revision = voteRevision
        if case .reveal(let current) = phase {
            // Apply locally stored hides immediately, even when offline.
            guard let visible = unseenReveal(current) else { boot(); return }
            if visible != current {
                yesterday = visible
                phase = .reveal(visible)
            }
            do {
                let token = try deviceTokenProvider.ownershipToken(for: voteOwner)
                let updated = try await api.fetchYesterday(deviceToken: token, owner: voteOwner)
                guard !Task.isCancelled, currentAttempt === attempt, isCurrentAccount, !isFinishingReveal else { return }
                if token == nil, updated?.selfClusterId == nil { return }
                if let latest = unseenReveal(updated), latest.id == current.id {
                    originalReveal = updated
                    yesterday = latest
                    phase = .reveal(latest)
                    return
                }
            } catch APIError.http(401) {
                guard !Task.isCancelled, currentAttempt === attempt, isCurrentAccount, !isFinishingReveal else { return }
                yesterday = nil
                errorMsg = Self.signInError
                phase = .error
                return
            } catch {
                return
            }
        } else if let question, !exploringPast {
            do {
                let latest = try await api.fetchTodayQuestion()
                guard !Task.isCancelled, currentAttempt === attempt, isCurrentAccount,
                      revision == voteRevision, !isSubmitting else { return }
                if latest == question {
                    await refreshVote(for: question)
                    return
                }
            } catch APIError.http(404) {
                // The old drop closed before a new one opened.
            } catch {
                // A transient connection failure doesn't establish a new drop.
                return
            }
        }
        guard !Task.isCancelled, currentAttempt === attempt, isCurrentAccount,
              revision == voteRevision, !isSubmitting, !isFinishingReveal else { return }
        boot()
    }

    private func restore(_ vote: CurrentVote) {
        guard vote.submissionId != selfSubmissionId || vote.clusterId != selfClusterId else { return }
        // Only identifiers are returned. Never attach a draft, a share, or a
        // new review opportunity to a vote recovered from another session.
        pendingSubmission = nil
        selfSubmissionId = vote.submissionId
        selfClusterId = vote.clusterId
        submitResponse = nil
        text = ""
        errorMsg = nil
        reviewState = .finished
    }

    private func refreshVote(for q: TodayQuestion) async {
        let attempt = currentAttempt
        let revision = voteRevision
        func stillCurrent() -> Bool {
            !Task.isCancelled && currentAttempt === attempt && isCurrentAccount && revision == voteRevision
        }
        do {
            let token = try deviceTokenProvider.ownershipToken(for: voteOwner)
            // A lookup outage after unlocking is separate from Keychain availability.
            if token != nil, stillCurrent(), errorMsg == Self.storageError { errorMsg = nil }
            let vote = try await api.fetchCurrentVote(
                questionId: q.id, deviceToken: token, owner: voteOwner
            )
            guard stillCurrent() else { return }
            // An account-only read cannot disprove a previous guest vote from this device.
            guard token != nil || vote != nil else {
                errorMsg = Self.storageError
                return
            }
            if errorMsg == Self.storageError { errorMsg = nil }
            if let vote {
                restore(vote)
                phase = .wordcloud(q)
            } else if selfSubmissionId != nil {
                answerDeleted()
            }
        } catch VoteTokenError.unavailable {
            if stillCurrent() { errorMsg = Self.storageError }
        } catch APIError.http(409) {
            if stillCurrent() { boot() }
        } catch APIError.http(401) {
            guard stillCurrent() else { return }
            errorMsg = Self.signInError
            phase = .error
        } catch {
            // Offline, older server, or malformed response. Preserve the local vote.
        }
    }

    // MARK: - loadQuestion (§2.3: 404 → archive substitute → noDrop/error)

    /// Leave the reveal before yielding to a new task, closing the double-tap window.
    @discardableResult
    private func startLoadAttempt() -> Task<Void, Never> {
        if questionInFlight { return Task {} }
        originalReveal = nil
        phase = .loading
        watchdogTask?.cancel()
        let attempt = Attempt()
        currentAttempt = attempt
        startWatchdog(attempt)
        let task = Task { [weak self] in
            guard let self else { return }
            await self.loadQuestion(attempt: attempt)
        }
        bootTask = task
        return task
    }

    private func loadQuestion(attempt: Attempt) async {
        guard canResolve(attempt), !questionInFlight else { return }
        questionInFlight = true
        defer {
            // Only the attempt that owns the flag may clear it — a stale
            // (superseded) fetch returning late must not unlock a fresh one.
            if currentAttempt === attempt { questionInFlight = false }
        }

        errorMsg = nil
        phase = .loading

        do {
            // The drop can close between these two calls. Re-read it once.
            for pass in 0...1 {
                let q = try await api.fetchTodayQuestion()
                guard canResolve(attempt) else { return }
                let vote: CurrentVote?
                do {
                    let token = try deviceTokenProvider.ownershipToken(for: voteOwner)
                    vote = try await api.fetchCurrentVote(
                        questionId: q.id, deviceToken: token, owner: voteOwner
                    )
                    guard canResolve(attempt) else { return }
                    if token == nil, vote == nil { errorMsg = Self.storageError }
                } catch VoteTokenError.unavailable {
                    guard canResolve(attempt) else { return }
                    errorMsg = Self.storageError
                    vote = nil
                } catch APIError.http(409) {
                    guard canResolve(attempt) else { return }
                    if pass == 0 { continue }
                    resolve(attempt, to: .noDrop)
                    return
                } catch APIError.http(401) {
                    guard canResolve(attempt) else { return }
                    errorMsg = Self.signInError
                    resolve(attempt, to: .error)
                    return
                } catch {
                    // This endpoint may not yet be deployed. Keep the question usable.
                    vote = nil
                }
                guard canResolve(attempt) else { return }
                showQuestion(q, exploringPast: false, attempt: attempt, vote: vote)
                return
            }
        } catch APIError.http(404) {
            // 404 = no live question. App-Review-critical fallback (§11.1):
            // let people explore the newest archive tile without voting.
            do {
                let page = try await api.fetchArchive(cursor: nil)
                guard canResolve(attempt) else { return }
                if let latest = page.tiles.first(where: { $0.questionId != DEMO_QUESTION.id }) {
                    let q = TodayQuestion(id: latest.questionId, text: latest.questionText)
                    showQuestion(q, exploringPast: true, attempt: attempt)
                } else {
                    resolve(attempt, to: .noDrop)
                }
            } catch {
                // RN parity (§2.3): archive fetch failure → no_drop.
                guard canResolve(attempt) else { return }
                resolve(attempt, to: .noDrop)
            }
        } catch {
            guard canResolve(attempt) else { return }
            errorMsg = Self.loadErrorMessage(error)
            resolve(attempt, to: .error)
        }
    }

    private func showQuestion(_ q: TodayQuestion, exploringPast: Bool, attempt: Attempt, vote: CurrentVote? = nil) {
        guard !q.id.isEmpty, q.id != DEMO_QUESTION.id, !q.text.isEmpty else {
            resolve(attempt, to: .noDrop)
            return
        }
        if exploringPast || pendingSubmission?.questionId != q.id { pendingSubmission = nil }
        question = q
        hiddenClusterIDs = hiddenStore.hiddenClusterIds()
        self.exploringPast = exploringPast
        renderedAt = Date()
        startListener(questionId: q.id)
        if let vote { restore(vote) }
        resolve(attempt, to: vote == nil ? .question(q) : .wordcloud(q))
    }

    /// Keep diagnostic detail separate from localized display text.
    private static func loadErrorMessage(_ error: Error) -> String {
        if case APIError.http(let status) = error {
            return "fetchTodayQuestion: \(status)"
        }
        return error.localizedDescription
    }

    // MARK: - Watchdog

    private func startWatchdog(_ attempt: Attempt) {
        let interval = watchdogInterval
        watchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard self.currentAttempt === attempt, !attempt.resolved else { return }
            guard case .loading = self.phase else { return }
            // Deadline hit while still loading: force the error card so the
            // user (and App Review) always reaches RETRY. Marking the attempt
            // resolved locks out a later, slower boot result.
            attempt.resolved = true
            self.phase = .error
        }
    }

    private func canResolve(_ attempt: Attempt) -> Bool {
        currentAttempt === attempt && !attempt.resolved && isCurrentAccount
    }

    /// Single-settle phase write for an attempt; cancels the watchdog.
    private func resolve(_ attempt: Attempt, to newPhase: Phase) {
        guard canResolve(attempt) else { return }
        attempt.resolved = true
        watchdogTask?.cancel()
        phase = newPhase
    }

    // MARK: - Firestore live listener (§2.4)

    /// Restarted on every question change (RN effect keyed on `question`);
    /// stays live through the wordcloud phase; stops on question swap/deinit.
    private func startListener(questionId: String) {
        listenerHandle?.stop()
        let attempt = currentAttempt
        listenerHandle = clusterSource.listen(questionId: questionId) { [weak self] next in
            guard let self, self.currentAttempt === attempt, self.isCurrentAccount else { return }
            var seen = Set<String>()
            self.clusters = next.filter {
                $0.count > 0 && Self.realCluster($0.id) && !$0.text.isEmpty && seen.insert($0.id).inserted
            }
        }
    }

    // MARK: - Submit (§2.7)

    /// Sends the answer UNTRIMMED (trim only gates the button) with
    /// dwell_ms = wall-clock ms since the question rendered.
    func submit(answer: String) async {
        guard isCurrentAccount else { accountDidChange(); return }
        guard case .question(let question) = phase, !exploringPast, !isSubmitting,
              !checkingStorage, errorMsg != Self.storageError,
              AnswerLength.message(for: answer) == nil,
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let owner = voteOwner
        voteRevision += 1
        let attempt = currentAttempt
        isSubmitting = true
        defer { if currentAttempt === attempt { isSubmitting = false } }
        text = answer
        errorMsg = nil
        guard let device = try? deviceTokenProvider.durableToken() else {
            errorMsg = Self.storageError
            return
        }
        // A timeout may happen after the server committed. Retry that exact
        // vote with the same nonce, even though its dwell time has increased.
        let pending = pendingSubmission
        let retry = pending?.questionId == question.id && pending?.deviceToken == device && pending?.rawText == answer
        let request = SubmitRequest(
            questionId: question.id, deviceToken: device, rawText: answer,
            dwellMs: max(0, Int(Date().timeIntervalSince(renderedAt) * 1000)),
            submissionNonce: retry ? pending?.submissionNonce : UUID()
        )
        pendingSubmission = request
        do {
            let result = try await api.submitAnswer(request, owner: owner)
            guard currentAttempt === attempt, isCurrentAccount else { return }
            guard !result.submissionId.isEmpty, Self.realCluster(result.clusterId), result.submissionCount > 0 else {
                errorMsg = "Couldn't confirm your vote. Try again."
                return
            }
            pendingSubmission = nil
            submitResponse = result
            selfClusterId = result.clusterId
            selfSubmissionId = result.submissionId
            phase = .wordcloud(question)
        } catch {
            guard currentAttempt === attempt, isCurrentAccount else { return }
            switch error {
            case APIError.server("question closed"):
                pendingSubmission = nil
                boot()
            case APIError.server("answer removed"):
                pendingSubmission = nil
                errorMsg = "Your previous vote was removed. Submit again to make a new vote."
            case APIError.server("already answered"):
                errorMsg = "There's already a vote for this drop. Check your sign-in and try again."
                await refreshVote(for: question)
            case APIError.http(401):
                errorMsg = Self.signInError
            default:
                errorMsg = Self.submitErrorMessage(error)
            }
        }
    }

    /// The server's `error` string verbatim (APIClient already falls back to
    /// "submit: <status>" inside APIError.server).
    private static func submitErrorMessage(_ error: Error) -> String {
        if case APIError.server(let message) = error {
            return message
        }
        return error.localizedDescription
    }

    // MARK: - Reveal completion (§2.6 — ordering is App-Review-relevant)

    /// Leaving Today, backgrounding, or starting a privacy change ends this
    /// specific opportunity. Don't make the next screen wait for an ad callback.
    func setRevealAdEligibility(_ allowed: Bool) {
        canOfferRevealAd = allowed
        guard !allowed, let pending = revealAdTask else { return }
        pending.cancel()
        revealAdTask = nil
        isFinishingReveal = false
        if isCurrentAccount, case .reveal = phase { startLoadAttempt() }
    }

    @discardableResult
    func revealComplete() -> Task<Void, Never> {
        if case .hiddenReveal = phase, isCurrentAccount { return startLoadAttempt() }
        guard case .reveal(let yesterday) = phase, !isFinishingReveal, isCurrentAccount else { return Task {} }
        // Mark before yielding. Neither interrupted loads nor double taps replay a reveal.
        revealStore.markRevealSeen(revealKey(yesterday.id))
        guard canOfferRevealAd, let hook = postRevealHook else { return startLoadAttempt() }
        isFinishingReveal = true
        let attempt = currentAttempt
        let owner = voteOwner
        let allowed: @MainActor () -> Bool = { [weak self] in
            guard let self, !Task.isCancelled, self.currentAttempt === attempt,
                  self.isFinishingReveal, self.canOfferRevealAd, self.isCurrentAccount,
                  self.voteOwner == owner, self.yesterday?.id == yesterday.id else { return false }
            return true
        }
        let task = Task { [weak self] in
            let shown = allowed() ? await hook(yesterday.id, allowed) : false
            guard let self, !Task.isCancelled, self.currentAttempt === attempt, self.isCurrentAccount else { return }
            self.revealAdTask = nil
            self.isFinishingReveal = false
            self.attemptedInterstitial = shown
            await self.startLoadAttempt().value
        }
        revealAdTask = task
        return task
    }

    // MARK: - Delete-own-answer reset (§2.8)

    /// Wordcloud onDeleted: back to the question with a fresh dwell timer.
    func answerDeleted() {
        guard case .wordcloud(let question) = phase, isCurrentAccount, !exploringPast else { return }
        voteRevision += 1
        pendingSubmission = nil
        errorMsg = nil
        reviewState = .finished
        selfClusterId = nil
        selfSubmissionId = nil
        submitResponse = nil
        text = ""
        renderedAt = Date()
        phase = .question(question)
    }
}

// MARK: - Production wiring

extension HomeViewModel {
    /// Real dependencies: APIClient with the Firebase ID-token provider,
    /// Keychain-backed device token + reveal gate, Firestore live clusters,
    /// post-reveal interstitial (Task 11 — once per question, silent on any
    /// failure; revealComplete keeps the markSeen → hook → loadQuestion order).
    nonisolated static func live() -> HomeViewModel {
        let vm = HomeViewModel(
            api: APIClient.forVoting(),
            deviceTokenProvider: DeviceTokenProvider(),
            revealStore: RevealStore(),
            clusterSource: FirestoreClusterSource(),
            identityProvider: { AuthService.shared.currentUserID }
        )
        // SwiftUI evaluates the StateObject factory on the main thread;
        // assumeIsolated lets this nonisolated factory finish the wiring.
        MainActor.assumeIsolated {
            vm.postRevealHook = { questionId, allowed in
                await AdManager.showPostRevealInterstitialIfNeeded(questionId: questionId, allowed: allowed)
            }
        }
        return vm
    }
}

// All tabs stay mounted. Only an explicit return to an already viewed cloud is a pause.
enum WordcloudReviewState {
    case waiting, viewed, away, finished
    enum Context { case waiting, visible, otherTab, interrupted }
    enum Completion { case countOnly, requestIfEligible }

    mutating func observe(_ context: Context, afterAd: Bool, cancel: () -> Void = {}) -> Completion? {
        guard self != .finished || context == .interrupted else { return nil }
        switch context {
        case .waiting:
            self = .waiting
        case .interrupted:
            self = .finished
            cancel()
        case .otherTab:
            if self == .viewed { self = .away }
        case .visible:
            if afterAd || self == .away {
                self = .finished
                return afterAd ? .countOnly : .requestIfEligible
            }
            self = .viewed
        }
        return nil
    }
}
