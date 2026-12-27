import SwiftUI
import StoreReviewSupport

// Only show real votes. Hiding or reporting an answer removes the sticker locally.
// Deleting a vote permits a fresh answer while the question is open.
//
// The cream background + PaperTexture live in RootView, under every phase
// (RN renders its own PaperTexture here; RootView already provides it).
// SHARE button (header, §4.4 gate) runs the Core/ShareCard todays_take
// pipeline — RN's offscreen ShareCardTodaysTake render target becomes an
// ImageRenderer capture, so no hidden view is mounted here.

struct WordcloudView: View {

    @ObservedObject var vm: HomeViewModel
    @StateObject private var moderation: ClusterModeration
    let selectedTab: AppTab
    let consentSettled: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.tabPresentationBusy) private var tabPresentationBusy
    @State private var review = ReviewOpportunity(afterCompletions: 2)
    @State private var deleting = false
    @State private var deleted = false
    @State private var showDeleteConfirm = false
    @State private var deleteErrorMessage: String?

    @Environment(\.appSafeAreaInsets) private var insets

    private let deviceTokenProvider: DeviceTokenProvider
    private let deleteSubmission: (String, String?, VoteOwner) async throws -> Void

    init(
        vm: HomeViewModel,
        selectedTab: AppTab,
        consentSettled: Bool,
        moderation: @autoclosure @escaping () -> ClusterModeration = ClusterModeration.live(),
        deviceTokenProvider: DeviceTokenProvider = DeviceTokenProvider(),
        deleteSubmission: @escaping (String, String?, VoteOwner) async throws -> Void = { submissionId, deviceToken, owner in
            try await APIClient.forVoting()
                .deleteOwnSubmission(submissionId: submissionId, deviceToken: deviceToken, owner: owner)
        }
    ) {
        self.vm = vm
        self.selectedTab = selectedTab
        self.consentSettled = consentSettled
        _moderation = StateObject(wrappedValue: moderation())
        self.deviceTokenProvider = deviceTokenProvider
        self.deleteSubmission = deleteSubmission
    }

    // MARK: - Derived state (§4.4)

    private var presenting: Bool {
        moderation.isBusy || deleting || showDeleteConfirm || deleteErrorMessage != nil
    }

    private var reviewContext: WordcloudReviewState.Context {
        // Settings owns account deletion, the manual review link and ad privacy options.
        guard scenePhase == .active, !tabPresentationBusy, selectedTab != .me, !presenting,
              !deleted else { return .interrupted }
        guard consentSettled, vm.hasLiveAnswerCloud(excluding: vm.hiddenClusterIDs) else { return .waiting }
        return selectedTab == .today ? .visible : .otherTab
    }

    private func interruptReview() {
        vm.reviewState = .finished
        review.cancel()
    }

    var body: some View {
        let context = reviewContext
        let needsRetry = vm.errorMsg == HomeViewModel.storageError
        let visible = vm.visibleClusters
        let maxCount = visible.map(\.count).max() ?? 0
        ScrollView {
            VStack(spacing: Spacing.sp4) {
                header
                if let question = vm.question {
                    Text(question.text)
                        .typeStyle(Typography.h2)
                        .multilineTextAlignment(.center)
                        .foregroundColor(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !vm.exploringPast, let answer = visible.first(where: { $0.id == vm.selfClusterId && $0.count > 1 }) {
                    Text(Self.matchLabel(votes: answer.count))
                        .font(Fonts.hankenBold(17))
                        .multilineTextAlignment(.center)
                        .foregroundColor(Palette.ink)
                }
                if needsRetry {
                    Button(vm.checkingStorage ? String(localized: "Checking…") : String(localized: "Unlock your iPhone and retry vote check")) {
                        Task { await vm.retryStorage() }
                    }
                    .font(Fonts.hankenBold(14))
                    .foregroundColor(Palette.redText)
                    .frame(minHeight: 44)
                    .disabled(vm.checkingStorage || deleting)
                } else if visible.contains(where: { $0.id != vm.selfClusterId }) {
                    Text("Tap another answer to hide or report it.")
                        .font(Fonts.hankenBold(13))
                        .multilineTextAlignment(.center)
                        .foregroundColor(Palette.inkSoft)
                }

                if visible.isEmpty {
                    Text(vm.exploringPast ? String(localized: "No answers to show.") : String(localized: "Your vote is in. Answers will appear here."))
                        .typeStyle(Typography.bodyL)
                        .foregroundColor(Palette.inkSoft)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, Spacing.sp6)
                } else {
                    CenteredWrapLayout {
                        ForEach(Array(visible.enumerated()), id: \.element.id) { i, cluster in
                            ClusterBubble(
                                id: cluster.id,
                                text: cluster.text,
                                count: cluster.count,
                                maxCount: maxCount,
                                isSelf: cluster.id == vm.selfClusterId,
                                colorIndex: i,
                                moderation: moderation
                            )
                        }
                    }
                }

                if vm.exploringPast {
                    Button("CHECK AGAIN") { vm.checkAgain() }
                        .font(Fonts.spaceSemiBold(13))
                        .foregroundColor(Palette.ink)
                        .frame(minHeight: 44)
                } else if vm.selfSubmissionId != nil && !deleted {
                    deleteRow
                }
            }
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, insets.top + Spacing.sp5)
            .padding(.bottom, insets.bottom + 96)
        }
        .scrollBounceBehavior(.basedOnSize)
        .preference(key: TabPresentationBusy.self, value: presenting)
        .task {
            // Moderation persists the hide before invoking this callback.
            moderation.onHidden = { [weak vm] _, _ in vm?.refreshHiddenContent() }
        }
        .onChange(of: context, initial: true) { _, context in
            if let completion = vm.reviewState.observe(context, afterAd: vm.attemptedInterstitial, cancel: review.cancel) {
                review.completed(allowRequest: completion == .requestIfEligible)
            }
        }
        .reviewWhenIdle(review, isIdle: context == .visible)
        .onReceive(ShareCardPresenter.shared.$activeShares) { if $0 > 0 { interruptReview() } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in interruptReview() }
        .simultaneousGesture(DragGesture().onChanged { _ in interruptReview() })
        .onDisappear { review.cancel() }
        // RN ActionSheetIOS 1:1 — UIAlertController with the exact promised
        // options (SwiftUI confirmationDialog drops the visible Cancel button
        // on iOS 26; see ModerationSheetHost).
        .background(ModerationSheetHost(moderation: moderation))
        .moderationAlerts(moderation)
    }

    static func matchLabel(votes: Int) -> String {
        votes == 2 ? String(localized: "1 other vote matches yours") : String(localized: "\((votes - 1).formatted()) other votes match yours")
    }

    // MARK: - Header (§6)

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            if !textSize.isAccessibilitySize {
                HStack {
                    votingStatus.fixedSize()
                    Spacer(minLength: 0)
                    shareButton.fixedSize()
                }
            }
            VStack(spacing: Spacing.sp3) {
                votingStatus
                shareButton
            }
            .multilineTextAlignment(.center)
        }
    }

    private var votingStatus: some View {
        let votes = LiveCounter.voteLabel(for: vm.liveCount, lowerBound: vm.liveCountIsLowerBound)
        let live = vm.liveCount > 0 ? String(localized: "\(votes) · OPEN NOW") : String(localized: "VOTING IS OPEN")
        return Text(vm.exploringPast ? String(localized: "PAST DROP · VOTING CLOSED") : live)
            .font(Fonts.spaceSemiBold(11))
            .kerning(1.4)
            .foregroundColor(Palette.inkSoft)
    }

    @ViewBuilder
    private var shareButton: some View {
        if shareEnabled, let question = vm.question {
            ShareButtonView(label: String(localized: "SHARE MY TAKE")) {
                guard shareEnabled, vm.question == question else { return }
                ShareCardPresenter.shared.share(
                    card: .todaysTake(questionText: question.text, userAnswer: vm.text, date: Self.dateLabel()),
                    questionId: question.id
                )
            }
        }
    }

    /// A recovered vote has no verified local answer text. Never share a
    /// previous draft, a withdrawn vote, or a take while deletion is pending.
    private var shareEnabled: Bool {
        guard vm.isCurrentAccount, !vm.exploringPast, !deleting, !deleted,
              let receipt = vm.submitResponse, vm.selfSubmissionId == receipt.submissionId,
              !vm.hiddenClusterIDs.contains(receipt.clusterId), let question = vm.question else { return false }
        return !question.id.isEmpty && !question.text.isEmpty && !vm.text.isEmpty
    }

    /// RN dateLabel = `new Date().toISOString().slice(0, 10)` — the UTC
    /// calendar date ("YYYY-MM-DD"), NOT the device-local date.
    static func dateLabel(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: now)
    }

    // MARK: - Delete row (§4.4 delete flow)

    private var deleteRow: some View {
        let shape = ClampedRoundedRectangle(cornerRadius: Radii.s)
        return Button {
            showDeleteConfirm = true
        } label: {
            Text(deleting ? String(localized: "DELETING…") : String(localized: "DELETE MY ANSWER"))
                .font(Fonts.spaceBold(12))
                .kerning(1.4)
                .foregroundColor(Palette.redText)
                // RN paddings (16 / 8) sit INSIDE the 2pt border box.
                .padding(.horizontal, Spacing.sp4 + 2)
                .padding(.vertical, Spacing.sp2 + 2)
                .frame(minHeight: 44)
                .background(shape.fill(Color.white))
                .overlay(shape.strokeBorder(Palette.ink, lineWidth: 2))
                .hardShadow(Shadows.s, shape: shape)
        }
        .buttonStyle(.plain)
        .disabled(deleting || vm.checkingStorage)
        .accessibilityLabel("Delete my answer")
        .frame(maxWidth: .infinity) // deleteRow { alignItems: center }
        .alert("Delete your answer?", isPresented: $showDeleteConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                guard let id = vm.selfSubmissionId else { return }
                let owner = vm.voteOwner
                Task { await performDelete(submissionId: id, owner: owner) }
            }
        } message: {
            Text("This removes your vote. Other votes for the same answer will stay. You can answer again while this drop is open.")
        }
        .alert(
            "Couldn't delete",
            isPresented: Binding(
                get: { deleteErrorMessage != nil },
                set: { if !$0 { deleteErrorMessage = nil } }
            )
        ) {
            Button("OK") {}
        } message: {
            Text(deleteErrorMessage ?? "")
        }
    }

    static func sendDelete(
        submissionId: String, owner: VoteOwner, provider: DeviceTokenProvider,
        send: (String, String?, VoteOwner) async throws -> Void
    ) async throws {
        let token = try provider.ownershipToken(for: owner)
        do {
            try await send(submissionId, token, owner)
        } catch APIError.http(403) where token == nil {
            // The account alone may not own a vote made here as a guest.
            throw VoteTokenError.unavailable
        }
    }

    private func performDelete(submissionId: String, owner: VoteOwner) async {
        guard !deleting, vm.isCurrentAccount, vm.voteOwner == owner, vm.selfSubmissionId == submissionId else { return }
        deleting = true
        defer { deleting = false }
        deleteErrorMessage = nil
        do {
            try await Self.sendDelete(
                submissionId: submissionId, owner: owner, provider: deviceTokenProvider, send: deleteSubmission
            )
        } catch {
            guard vm.isCurrentAccount, vm.voteOwner == owner, vm.selfSubmissionId == submissionId else { return }
            deleteErrorMessage = Self.deleteErrorMessage(error)
            return
        }
        guard vm.isCurrentAccount, vm.voteOwner == owner, vm.selfSubmissionId == submissionId else { return }
        deleted = true
        vm.answerDeleted()
    }

    private static func deleteErrorMessage(_ error: Error) -> String {
        switch error {
        case VoteTokenError.unavailable: return HomeViewModel.storageMessage
        case APIError.http(401): return HomeViewModel.signInMessage
        case APIError.http(403): return String(localized: "Sign in with the account you used to submit this answer.")
        default: return String(localized: "We couldn't confirm the deletion. Please try again.")
        }
    }
}
