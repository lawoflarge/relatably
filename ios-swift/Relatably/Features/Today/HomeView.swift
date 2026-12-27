import SwiftUI

// TODAY tab — phase switch over HomeViewModel (home-flow.md §3).
// The cream background + PaperTexture live in RootView, under every phase.

/// Foreground content checks run independently of third-party consent.
/// Only the optional reveal ad waits for the consent callbacks.
struct TodayAvailability {
    let visible: Bool
    let refreshPending: Bool

    func canRefresh(loading: Bool) -> Bool {
        visible && refreshPending && !loading
    }

    func canOfferAd(consentReady: Bool) -> Bool {
        visible && !refreshPending && consentReady
    }
}

struct HomeView: View {

    @StateObject private var vm: HomeViewModel
    @StateObject private var authState = AuthState()
    @StateObject private var revealModeration = ClusterModeration.live()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.tabPresentationBusy) private var tabPresentationBusy
    @State private var refreshPending = false
    @State private var sharing = false
    @State private var consentSettled = false
    private let selectedTab: AppTab

    init(selectedTab: AppTab = .today, viewModel: @autoclosure @escaping () -> HomeViewModel = HomeViewModel.live()) {
        self.selectedTab = selectedTab
        _vm = StateObject(wrappedValue: viewModel())
    }

    private var availability: TodayAvailability {
        TodayAvailability(
            visible: selectedTab == .today && scenePhase == .active
                && !tabPresentationBusy && !revealModeration.isBusy && !sharing,
            refreshPending: refreshPending
        )
    }

    private var canOfferRevealAd: Bool {
        availability.canOfferAd(consentReady: consentSettled && AdManager.privacy.ready)
    }

    private var canRefresh: Bool {
        availability.canRefresh(loading: vm.isSubmitting || vm.isFinishingReveal || vm.phase == .loading)
    }

    var body: some View {
        ZStack {
            if vm.isCurrentAccount { content } else { loadingView }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { vm.bootIfNeeded() }
        .onAppear { vm.setRevealAdEligibility(canOfferRevealAd) }
        .onDisappear { vm.setRevealAdEligibility(false) }
        .onChange(of: canOfferRevealAd) { _, allowed in vm.setRevealAdEligibility(allowed) }
        .onReceive(authState.$userID) { _ in vm.accountDidChange() }
        .onChange(of: selectedTab) { _, tab in
            // RootTabs keeps this view mounted while Archive and Me edit local hides.
            if tab == .today { vm.refreshHiddenContent() }
        }
        .onChange(of: scenePhase) { _, phase in
            // An inactive transition alone can be the share sheet or a system prompt.
            if phase == .background { refreshPending = true }
        }
        .onReceive(ShareCardPresenter.shared.$activeShares) { sharing = $0 > 0 }
        .task(id: canRefresh) {
            // Switching tabs or opening a sheet cancels an outstanding check.
            guard canRefresh else { return }
            await vm.refreshOnForeground()
            if !Task.isCancelled { refreshPending = false }
        }
        .task {
            await AdManager.gatherConsent()
            AdManager.initAds()
            consentSettled = true
        }
    }

    @ViewBuilder private var content: some View {
        switch vm.phase {
        case .loading:
            loadingView

        case .reveal, .hiddenReveal:
            // Keep the sheet and its report result alive when hiding the winner
            // immediately replaces the reveal with the hidden-result screen.
            ZStack {
                if case .reveal(let yesterday) = vm.phase {
                    RevealView(
                        yesterday: yesterday,
                        onModerate: {
                            guard vm.isCurrentAccount, vm.phase == .reveal(yesterday) else { return }
                            revealModeration.openWinner(for: yesterday)
                        },
                        onComplete: { vm.revealComplete() }
                    )
                    .id(yesterday.revealPresentationID)
                } else {
                    StatusCard(
                        heading: String(localized: "results hidden"),
                        message: String(localized: "You hid the winning answer. You can unhide it in Me or continue to today's question."),
                        detail: nil,
                        buttonLabel: String(localized: "CONTINUE"),
                        rotationDegrees: -1.5,
                        action: { vm.revealComplete() }
                    )
                }
            }
            .disabled(vm.isFinishingReveal || revealModeration.isBusy)
            .background(ModerationSheetHost(moderation: revealModeration))
            .preference(key: TabPresentationBusy.self, value: revealModeration.isBusy)
            .moderationAlerts(revealModeration)
            .onAppear {
                revealModeration.onHidden = { [weak vm] _, _ in vm?.refreshHiddenContent() }
            }

        case .question(let question):
            QuestionView(vm: vm, question: question)
                .id(question.id)

        case .wordcloud:
            WordcloudView(vm: vm, selectedTab: selectedTab, consentSettled: consentSettled)
                .id(vm.selfSubmissionId)

        case .noDrop:
            StatusCard(
                heading: String(localized: "no drop yet"),
                message: String(localized: "today's question hasn't unlocked. one question, one global drop, once a day at a random moment in UTC."),
                detail: nil,
                buttonLabel: String(localized: "CHECK AGAIN"),
                rotationDegrees: -1.5,
                action: { vm.checkAgain() }
            )

        case .error:
            let signInFailed = vm.errorMsg == HomeViewModel.signInError
            StatusCard(
                heading: signInFailed ? String(localized: "check your sign-in") : String(localized: "no signal"),
                message: signInFailed ? HomeViewModel.signInMessage : String(localized: "couldn't reach the drop. tap to retry."),
                detail: signInFailed ? nil : vm.displayError,
                buttonLabel: String(localized: "RETRY"),
                rotationDegrees: 1.5,
                action: { vm.retry() }
            )
        }
    }

    // MARK: - Loading (§3: centered text, NO spinner)

    private var loadingView: some View {
        Text("preparing today's drop…")
            .font(Fonts.hankenBold(16)) // bodyL family, hardcoded 16 (RN styles.muted)
            .foregroundColor(Palette.inkSoft)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - no_drop / error card (§3 — identical card, mirrored rotation)

private struct StatusCard: View {

    let heading: String
    let message: String
    let detail: String?
    let buttonLabel: String
    let rotationDegrees: Double
    let action: () -> Void

    var body: some View {
        // The card carries the only action in the no-drop and error phases, and
        // BagelFatOne/HankenGrotesk are custom faces that grow with the text
        // size, so at the largest step the button left the screen. Scrollable
        // now; the outer centring frame is unchanged.
        GeometryReader { proxy in
        ScrollView {
        VStack(spacing: Spacing.sp3) { // gap 12
            Text(heading)
                .typeStyle(Typography.h2)
                .foregroundColor(Palette.ink)
                .multilineTextAlignment(.center)

            Text(message)
                .typeStyle(Typography.bodyL)
                .foregroundColor(Palette.inkSoft)
                .multilineTextAlignment(.center)

            if let detail {
                Text(detail)
                    .font(Fonts.hankenBold(Typography.bodyS.size)) // 13, red
                    .foregroundColor(Palette.red)
                    .multilineTextAlignment(.center)
            }

            Button(action: action) {
                Text(buttonLabel)
                    .font(Fonts.spaceSemiBold(13))
                    .kerning(1.3)
                    .multilineTextAlignment(.center)
                    .foregroundColor(Palette.cream)
                    // RN paddings (24 / 12) sit INSIDE the 3pt border box.
                    .padding(.horizontal, Spacing.sp5 + 3)
                    .padding(.vertical, Spacing.sp3 + 3)
                    .background(Capsule().fill(Palette.pink))
                    .overlay(Capsule().strokeBorder(Palette.ink, lineWidth: 3))
                    .hardShadow(Shadows.s, shape: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, Spacing.sp2) // marginTop 8
        }
        // RN card padding 24 sits inside the 3pt border box.
        .padding(Spacing.sp5 + 3)
        .frame(maxWidth: 360)
        .background(RoundedRectangle(cornerRadius: Radii.m).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: Radii.m).strokeBorder(Palette.ink, lineWidth: 3))
        .hardShadow(Shadows.m, shape: RoundedRectangle(cornerRadius: Radii.m))
        .rotationEffect(.degrees(rotationDegrees))
        .padding(.horizontal, Spacing.gutter) // 22
        .padding(.vertical, Spacing.sp5)
        .frame(maxWidth: .infinity, minHeight: proxy.size.height) // centred while it fits
        }
        .scrollBounceBehavior(.basedOnSize)
        }
    }
}
