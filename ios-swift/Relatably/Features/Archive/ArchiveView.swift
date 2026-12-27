import SwiftUI
import UIKit

// Archive tab — 1:1 port of ios/src/screens/ArchiveScreen.tsx (+ the tab
// container ios/app/(tabs)/archive.tsx) per
// docs/superpowers/plans/rn-extraction/archive.md §3/§4.
//
// Navigation: RN pushes the hidden tab-level route archive/[id]
// (expo-router). Here a NavigationStack lives INSIDE the kept-alive archive
// tab, so pushing detail never re-boots any other tab's VM. RN renders no
// back chrome (§2) — the detail hides the nav bar; back = the standard iOS
// edge-swipe (SwipeBackEnabler in ArchiveDetailView) or re-entering the
// ARCHIVE tab, which pops to the list exactly like RN's tab button does
// (RootTabs bumps `popToRootTrigger` on every switch to the archive tab).
//
// Not ported: the ad interleave after every 8th tile — BannerAdSlot renders
// null in production (banner placements intentionally disabled, §4.1), and
// porting the empty rows would only reproduce the RN double-gap artifact
// (§9.3). Same decision as Board.

struct ArchiveView: View {

    // The date comes from the same timestamp as the archive detail.
    static let emptyHeading = String(localized: "fresh archive")
    static let emptyBody = String(localized: "Past questions and answers will appear here after the first reveal.")
    static let dateTabFallback = "\u{2014}"

    @StateObject private var vm: ArchiveViewModel
    @State private var path: [String] = []

    /// Bumped by RootTabs whenever the ARCHIVE tab is (re-)selected — pops
    /// the stack to the list, mirroring RN where the tab button always
    /// targets the list screen.
    let popToRootTrigger: Int

    /// True while ARCHIVE is the selected tab. RN (expo-router) mounts tab
    /// screens lazily on FIRST focus — the keep-alive shell constructs this
    /// view at launch, so the first flip to true is the RN mount moment and
    /// gates the initial fetch (later switches never refetch; bootIfNeeded
    /// is once-per-VM-lifetime).
    let isActive: Bool

    @Environment(\.appSafeAreaInsets) private var insets

    init(
        popToRootTrigger: Int = 0,
        isActive: Bool = true,
        vm: @autoclosure @escaping () -> ArchiveViewModel = ArchiveViewModel.live()
    ) {
        self.popToRootTrigger = popToRootTrigger
        self.isActive = isActive
        _vm = StateObject(wrappedValue: vm())
    }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: String.self) { questionId in
                    ArchiveDetailView(questionId: questionId, onAnswersChanged: { vm.refreshHiddenContent() })
                }
        }
        // Fetch on the first visit. Keep initial errors visible on later visits.
        .onChange(of: isActive, initial: true) { _, active in
            if active {
                vm.refreshHiddenContent()
                vm.bootIfNeeded()
            }
        }
        .onChange(of: path) { _, path in
            if path.isEmpty { vm.refreshHiddenContent() }
        }
        .onChange(of: popToRootTrigger) { path.removeAll() }
        .preference(key: TabPresentationBusy.self, value: !isActive && vm.loading)
    }

    // MARK: - Screen (empty state ⊕ list, §4.2/§4.3)

    @ViewBuilder
    private var content: some View {
        // Pushed NavigationStack destinations don't inherit RootView's
        // backdrop, so this screen draws its own cream + texture (RN does
        // the same per screen).
        ZStack {
            Palette.cream.ignoresSafeArea()
            PaperTexture()
            if vm.tiles.isEmpty && vm.loading {
                ProgressView("Loading questions")
                    .tint(Palette.pink)
            } else if vm.tiles.isEmpty && vm.showLoadError {
                ContentUnavailableView {
                    Label(ArchiveViewModel.loadErrorTitle, systemImage: "arrow.clockwise")
                } actions: {
                    Button("Try again") { vm.boot() }
                        .buttonStyle(.borderedProminent)
                        .tint(Palette.ink)
                        .frame(minHeight: 44)
                }
                .padding(.bottom, insets.bottom + 72)
            } else if vm.tiles.isEmpty {
                emptyState
            } else {
                list
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: Spacing.sp3) { // gap 12
            Text(vm.nextCursor == nil ? Self.emptyHeading : String(localized: "earlier rounds"))
                .typeStyle(Typography.h2)
                .foregroundColor(Palette.ink)
                .multilineTextAlignment(.center)
            Text(vm.nextCursor == nil ? Self.emptyBody : String(localized: "No visible rounds on this page. You can look further back."))
                .typeStyle(Typography.bodyL)
                .foregroundColor(Palette.inkSoft)
                .multilineTextAlignment(.center)
            pagination
        }
        .padding(Spacing.sp5) // paddingH/V 24
        .frame(maxWidth: 360)
        .background(RoundedRectangle(cornerRadius: Radii.m).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: Radii.m).strokeBorder(Palette.ink, lineWidth: 3))
        .hardShadow(Shadows.m, shape: RoundedRectangle(cornerRadius: Radii.m))
        .rotationEffect(.degrees(-1.5))
        .padding(.horizontal, Spacing.gutter)
    }

    // A filtered or interrupted page may leave the last tile unchanged.
    @ViewBuilder
    private var pagination: some View {
        if vm.nextCursor != nil {
            if vm.loading {
                ProgressView("Loading earlier rounds").tint(Palette.pink)
            } else {
                Button("Load earlier rounds") { vm.loadMore() }
                    .font(Fonts.spaceBold(15))
                    .foregroundStyle(Palette.ink)
                    .frame(minHeight: 44)
            }
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: Spacing.sp5) {
                Text("the archive")
                    .typeStyle(Typography.h2)
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Array(vm.tiles.enumerated()), id: \.element.questionId) { index, tile in
                    tileCard(tile, index: index)
                        .onAppear {
                            // RN onEndReached (threshold 0.5): fetch more as
                            // the end comes into view. LazyVStack equivalent:
                            // the last tile materializing. VM re-guards.
                            if index == vm.tiles.count - 1 && vm.nextCursor != nil {
                                vm.loadMore()
                            }
                        }
                }
                pagination
            }
            .padding(.top, insets.top + Spacing.sp5) // safe-area top + 24
            .padding(.horizontal, Spacing.gutter)    // 22
            .padding(.bottom, 120)                   // clears the floating tab pill
        }
        // RN FlatList measures its padding from the PHYSICAL top/bottom and
        // scrolls under the status bar; the NavigationStack would otherwise
        // re-apply the safe area ON TOP of the manual insets.top padding.
        .ignoresSafeArea()
    }

    // MARK: - Tile (§4.4)

    private func tileCard(_ tile: ArchiveTile, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tile.questionText)
                .typeStyle(TypeStyle(family: Fonts.hankenGroteskBold, size: 11, lineHeight: 14))
                .foregroundColor(Palette.inkSoft)
                .lineLimit(3)
                .padding(.bottom, Spacing.sp2)
            if let winner = vm.visibleVerdict(for: tile) {
                Text(winner)
                    .typeStyle(TypeStyle(family: Fonts.bagelFatOne, size: 18, lineHeight: 18))
                    .foregroundColor(Palette.pinkText)
                    .lineLimit(1)
                    .padding(.bottom, Spacing.sp2)
            }
            ArchiveTileThumbnail(texts: vm.visibleAnswers(for: tile))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Spacing.sp6 + 2)  // 34
        .padding(.horizontal, Spacing.sp3)
        .padding(.bottom, Spacing.sp3)
        .frame(minHeight: 130, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Radii.m).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: Radii.m).strokeBorder(Palette.ink, lineWidth: 2))
        .hardShadow(Shadows.s, shape: RoundedRectangle(cornerRadius: Radii.m))
        // Date tab sticker overlapping the top edge (absolute top -10 left 10).
        .overlay(alignment: .topLeading) { dateTab(tile).offset(x: 10, y: -10) }
        // Rotation alternates by TILE index (§4.4): even → -1.5°, odd → +1.5°.
        .rotationEffect(.degrees(index % 2 == 0 ? -1.5 : 1.5))
        .contentShape(RoundedRectangle(cornerRadius: Radii.m))
        .onTapGesture { path.append(tile.questionId) }
        .contextMenu {
            if let card = vm.shareCard(for: tile) {
                Button("Share card + App Store link", systemImage: "square.and.arrow.up") {
                    ShareCardPresenter.shared.share(card: card, questionId: tile.questionId)
                }
            }
        }
    }

    private func dateTab(_ tile: ArchiveTile) -> some View {
        let date = ArchiveDetailViewModel.formatDate(iso: tile.createdAt)
        return Text(date == ArchiveDetailViewModel.invalidDate ? Self.dateTabFallback : date)
            .font(Fonts.spaceBold(10)) // micro family, size overridden to 10
            .kerning(1.4)
            .foregroundColor(Palette.cream)
            .padding(.horizontal, Spacing.sp2)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Palette.ink))
    }
}

// MARK: - ArchiveTileThumbnail (§4.5, entire RN component)

struct ArchiveTileThumbnail: View {

    let texts: [String]

    /// FILLS verbatim — mint, lemon, blue, #FFD7E8 (4th unreachable: max 3).
    private static let fills: [Color] = [Palette.mint, Palette.lemon, Palette.blue, Color(hex: 0xFFD7E8)]

    var body: some View {
        let visible = Array(texts.prefix(3))
        if !visible.isEmpty {
            WrapLayout(spacing: 6) { // row, gap 6, flexWrap
                ForEach(Array(visible.enumerated()), id: \.offset) { i, text in
                    bubble(text, index: i)
                }
            }
        }
    }

    private func bubble(_ text: String, index: Int) -> some View {
        Text(text)
            .font(Fonts.hankenBold(11))
            .foregroundColor(Palette.ink)
            .lineLimit(1)
            .padding(.horizontal, Spacing.sp2)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: Radii.s).fill(Self.fills[index % Self.fills.count]))
            .overlay(RoundedRectangle(cornerRadius: Radii.s).strokeBorder(Palette.ink, lineWidth: 2))
            // Scale about center, layout keeps the unscaled size (RN transform).
            .scaleEffect(1 - Double(index) * 0.12) // 1.0, 0.88, 0.76
    }
}

// MARK: - WrapLayout (RN flexDirection row + flexWrap wrap + gap)

/// Minimal wrapping HStack: rows fill left-to-right and wrap when a bubble
/// would overflow the tile width, with `spacing` between items and rows.
struct WrapLayout: Layout {

    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = frames(proposal: proposal, subviews: subviews).frames
        for (index, subview) in subviews.enumerated() {
            let frame = placed[index]
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let maxWidth = proposal.width ?? .infinity
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(
                ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
            )
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            totalWidth = max(totalWidth, x - spacing)
        }
        return (CGSize(width: totalWidth, height: y + rowHeight), frames)
    }
}
