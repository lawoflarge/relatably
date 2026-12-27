import SwiftUI
import UIKit

// Archive detail — 1:1 port of ios/src/screens/ArchiveDetailScreen.tsx per
// docs/superpowers/plans/rn-extraction/archive.md §5.
//
// The same sheet handles hiding and reporting in the archive and today’s word cloud.
//
// RN renders no back chrome (§2/§9.10: headerShown false, route hidden from
// the tab bar) — nav bar hidden here too; back = iOS edge-swipe
// (SwipeBackEnabler below) or re-selecting the ARCHIVE tab (pops to list,
// see ArchiveView.popToRootTrigger).

struct ArchiveDetailView: View {

    // Copy verbatim (§5.3/§5.4): … is U+2026, ⋯ is U+22EF.
    static let loadingLabel = String(localized: "loading…")
    static let errorText = String(localized: "couldn't load this archive entry.")
    static let modHint = String(localized: "Tap ⋯ on any answer to hide or report it")
    static let modDots = "\u{22EF}"
    static let shareLabel = String(localized: "SHARE")

    private let onAnswersChanged: () -> Void
    @StateObject private var vm: ArchiveDetailViewModel
    @StateObject private var moderation: ClusterModeration
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.appSafeAreaInsets) private var insets

    init(
        questionId: String,
        onAnswersChanged: @escaping () -> Void = {},
        vm: (() -> ArchiveDetailViewModel)? = nil,
        moderation: @autoclosure @escaping () -> ClusterModeration = ClusterModeration.live()
    ) {
        self.onAnswersChanged = onAnswersChanged
        _vm = StateObject(wrappedValue: vm?() ?? ArchiveDetailViewModel.live(questionId: questionId))
        _moderation = StateObject(wrappedValue: moderation())
    }

    var body: some View {
        ZStack {
            Palette.cream.ignoresSafeArea()
            PaperTexture()
            content
        }
        .toolbar(.hidden, for: .navigationBar)
        .background(SwipeBackEnabler())
        // Deterministic back-swipe: RN renders no back chrome (§9.10), and
        // with the nav bar hidden the UIKit edge-pop can be unavailable —
        // a left-edge, mostly-horizontal drag always pops. simultaneous so
        // the cluster ScrollView keeps scrolling normally.
        .simultaneousGesture(
            DragGesture(minimumDistance: 20, coordinateSpace: .global)
                .onEnded { value in
                    if value.startLocation.x < 44,
                       value.translation.width > 80,
                       value.translation.width > abs(value.translation.height) {
                        dismiss()
                    }
                }
        )
        // RN ActionSheetIOS 1:1 — the shared cluster sheet host (same
        // UIAlertController as the wordcloud's "…" sheet).
        .background(ModerationSheetHost(moderation: moderation))
        .preference(key: TabPresentationBusy.self, value: moderation.isBusy)
        .moderationAlerts(moderation)
        .task {
            // §5.2: local hide/report/block drops the row immediately.
            moderation.onHidden = { [weak vm, onAnswersChanged] id, _ in
                vm?.handleHidden(id: id)
                onAnswersChanged()
            }
            vm.bootIfNeeded()
        }
    }

    // MARK: - State machine (§5.1/§5.3)

    @ViewBuilder
    private var content: some View {
        switch vm.state {
        case .loading:
            VStack(spacing: Spacing.sp3) { // gap 12
                ProgressView()
                    .controlSize(.large)
                    .tint(Palette.pink)
                Text(Self.loadingLabel)
                    .font(Fonts.hankenBold(15))
                    .foregroundColor(Palette.inkSoft)
            }
        case .error:
            VStack(spacing: Spacing.sp3) {
                Text(Self.errorText)
                    .font(Fonts.hankenBold(15))
                    .foregroundColor(Palette.redText)
                    .multilineTextAlignment(.center)
                Button("Try again") { vm.boot() }
                    .buttonStyle(.bordered)
                Button("Back to archive") { dismiss() }
            }
            .padding(.horizontal, Spacing.sp5)
        case .ready(let detail):
            ready(detail)
        }
    }

    // MARK: - Ready layout (§5.4, top → bottom)

    private func ready(_ detail: ArchiveDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Button { dismiss() } label: {
                    Label("Archive", systemImage: "chevron.left")
                        .font(Fonts.hankenBold(16))
                        .frame(minHeight: 44)
                }
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, Spacing.gutter)
                .accessibilityLabel("Back to archive")
                header(detail)
                Text(vm.visibleClusters.isEmpty ? String(localized: "No visible answers for this question.") : Self.modHint)
                    .font(Fonts.hankenBold(13))
                    .foregroundColor(Palette.inkSoft)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, Spacing.sp2)
                    .frame(maxWidth: .infinity)
                LazyVStack(spacing: 0) {
                    ForEach(vm.visibleClusters, id: \.id) { cluster in
                        clusterRow(cluster)
                    }
                }
            }
            .padding(.bottom, 120)
        }
        .padding(.top, insets.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(edges: .top)
    }

    private func header(_ detail: ArchiveDetail) -> some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.sp3))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Spacing.sp3))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                dateTab(detail)
                    .padding(.bottom, Spacing.sp2)
                if !vm.verdict.isEmpty {
                    Text(vm.verdict)
                        .typeStyle(Typography.h2)
                        .foregroundColor(Palette.pinkText)
                        .padding(.bottom, Spacing.sp2)
                }
                Text(detail.text)
                    .typeStyle(Typography.bodyL)
                    .foregroundColor(Palette.inkSoft)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            shareButton(detail)
        }
        .padding(.horizontal, Spacing.gutter) // 22
        .padding(.top, Spacing.sp3)           // 12
        .padding(.bottom, Spacing.sp4)        // 16
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.ink).frame(height: 2)
        }
    }

    private func dateTab(_ detail: ArchiveDetail) -> some View {
        Text(ArchiveDetailViewModel.formatDate(iso: detail.createdAt).uppercased())
            .font(Fonts.spaceBold(10)) // micro family, size overridden to 10
            .kerning(1.4)
            .foregroundColor(Palette.cream)
            .padding(.horizontal, Spacing.sp2)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Palette.ink))
    }

    @ViewBuilder
    private func shareButton(_ detail: ArchiveDetail) -> some View {
        if let card = ShareCard.archiveDetail(detail, hiding: vm.hiddenIds) {
            ShareButtonView(label: Self.shareLabel) {
                ShareCardPresenter.shared.share(card: card, questionId: detail.id)
            }
        }
    }

    // MARK: - Ranked cluster row (§5.4 item 3)

    private func clusterRow(_ cluster: ArchiveDetailCluster) -> some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.sp2))
            : AnyLayout(HStackLayout(spacing: Spacing.sp3))
        return layout {
            Text(verbatim: "#\(cluster.finalRank)")
                .font(Fonts.spaceSemiBold(11)) // typography.label
                .kerning(1.1)
                .foregroundColor(Palette.ink)
                .padding(Spacing.sp1)
                .frame(minWidth: 36, minHeight: 36)
                .background(RoundedRectangle(cornerRadius: Radii.s).fill(Palette.lemon))
                .overlay(RoundedRectangle(cornerRadius: Radii.s).strokeBorder(Palette.ink, lineWidth: 2))
                .hardShadow(Shadows.s, shape: RoundedRectangle(cornerRadius: Radii.s))
            Text(cluster.canonicalText)
                .font(Fonts.hankenBold(15))
                .foregroundColor(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(ArchiveDetailViewModel.pctLabel(cluster.finalPctOfTotal))
                .font(Fonts.hankenBold(13))
                .foregroundColor(Palette.inkSoft)
            Button {
                moderation.openSheet(id: cluster.id, text: cluster.canonicalText)
            } label: {
                Text(Self.modDots)
                    .font(Fonts.bagel(22))
                    .foregroundColor(Palette.inkSoft)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide or report \"\(cluster.canonicalText)\"")
        }
        .padding(.horizontal, Spacing.gutter) // 22
        .padding(.vertical, Spacing.sp3)      // 12
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.cream2).frame(height: 1)
        }
    }
}

// MARK: - SwipeBackEnabler

/// With the nav bar hidden, UIKit disables the interactive pop gesture; this
/// re-enables the edge swipe (only when there is something to pop) so the
/// chromeless RN layout keeps a native way back.
private struct SwipeBackEnabler: UIViewControllerRepresentable {

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var nav: UINavigationController?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            attach()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attach() // the nav controller may only be reachable post-push
        }

        private func attach() {
            guard nav == nil, let found = navigationController else { return }
            nav = found
            found.interactivePopGestureRecognizer?.delegate = self
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            (nav?.viewControllers.count ?? 0) > 1
        }
    }
}
