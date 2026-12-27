import SwiftUI

// Reveal the ranked answers in reverse order, then show the final tally.
// The player can share, report the winner or continue to the next question.
//
// Share actions open a native sheet with the visible result and the app link.
//
// The cream background + PaperTexture live in RootView (same convention as
// WordcloudView — RN sets its own flat cream here).

extension ClusterModeration {
    func openWinner(for result: Yesterday) {
        guard let winner = result.visibleWinner else { return }
        openSheet(id: winner.id, text: winner.canonicalText)
    }
}

struct RevealView: View {

    let yesterday: Yesterday
    let onModerate: () -> Void
    let onComplete: () -> Void

    /// RN `step` state: number of bubbles currently out.
    @State private var step = 0
    @Environment(\.appSafeAreaInsets) private var insets
    /// RN consumers of reducedMotion.ts gate decorative motion off; the
    /// countdown itself is discrete and stays (it is content, not motion).
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Derived state (§1.2/§1.3 verbatim)

    /// Reveal order #10 → #1 — descending final_rank, stable on ties
    /// (JS Array.sort is stable; Swift's sorted() is not, hence the index).
    private var reversed: [YesterdayCluster] {
        yesterday.topClusters.enumerated()
            .sorted { a, b in
                if a.element.finalRank != b.element.finalRank {
                    return a.element.finalRank > b.element.finalRank
                }
                return a.offset < b.offset
            }
            .map(\.element)
    }

    private var done: Bool { step >= reversed.count }

    /// All bubbles vanish the tick `done` flips (§7.1) — verbatim.
    private var visible: [YesterdayCluster] { done ? [] : Array(reversed.prefix(step)) }

    private var verdict: YesterdayCluster? {
        yesterday.visibleWinner
    }

    /// Crown CTA gate (§7.13): self cluster IS the rank-1 cluster.
    private var calledIt: Bool {
        yesterday.selfClusterId != nil && verdict?.id == yesterday.selfClusterId
    }

    // MARK: - Body

    private var question: some View {
        Text(yesterday.text)
            .typeStyle(Typography.h2)
            .foregroundColor(Palette.ink)
            .multilineTextAlignment(.center)
            .padding(.bottom, Spacing.sp5)
    }

    var body: some View {
        Group {
            if done {
                // Keep Continue reachable for long answers and large text.
                GeometryReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            Text("LAST ROUND")
                                .font(Fonts.spaceBold(12))
                                .kerning(1.6)
                                .foregroundStyle(Palette.inkSoft)
                                .padding(.bottom, Spacing.sp3)
                            question
                            if let verdict {
                                resultCard(verdict)
                                Button(action: onModerate) {
                                    Label("Hide or report", systemImage: "ellipsis.circle")
                                        .font(Fonts.hankenBold(15))
                                        .foregroundColor(Palette.ink)
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Hide or report the winning answer")
                            }
                            cta
                        }
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            } else {
                VStack(spacing: 0) {
                    question
                    CenteredWrapLayout {
                        ForEach(Array(visible.enumerated()), id: \.offset) { _, cluster in
                            bubble(cluster)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .padding(.top, insets.top + Spacing.sp5)
        .padding(.horizontal, Spacing.gutter) // 22
        .task {
            // RN setInterval(1000): one tick per second; the interval clears
            // itself once every bubble is out (guard) or on disappear
            // (task cancellation = clearInterval cleanup).
            while !Task.isCancelled && step < reversed.count {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                advance()
            }
        }
    }

    /// One tick. Sticker pop per Motion.Reveal (700 ms, overshoot 1.15) —
    /// skipped entirely when Reduce Motion is on (discrete appearance,
    /// which is also the RN component's literal behavior).
    private func advance() {
        if reduceMotion {
            step += 1
        } else {
            withAnimation(.spring(duration: Motion.Reveal.duration / 1000, bounce: 0.3)) {
                step += 1
            }
        }
    }

    // MARK: - Bubble (§1.4/§1.5)

    private func bubble(_ cluster: YesterdayCluster) -> some View {
        let isSelf = cluster.id == yesterday.selfClusterId
        return Text(cluster.canonicalText)
            // fontSize = 14 + final_pct_of_total * 40 (pct is a 0..1 fraction)
            .font(Fonts.hankenBold(14 + cluster.finalPctOfTotal * 40))
            .foregroundColor(isSelf ? Palette.pink : Palette.inkSoft)
            // selfBubble: hot-pink ring shadow instead of neon glow
            // (RN textShadowColor pink, textShadowRadius 6, no offset).
            .shadow(color: isSelf ? Palette.pink : .clear, radius: isSelf ? 6 : 0)
            .padding(6) // RN margin 6 per bubble
            .transition(reduceMotion ? .identity : .scale.combined(with: .opacity))
    }

    private func resultCard(_ winner: YesterdayCluster) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radii.l)
        return VStack(spacing: Spacing.sp3) {
            Text(calledIt ? String(localized: "★ YOU CALLED IT") : String(localized: "TOP ANSWER"))
                .font(Fonts.spaceBold(13))
                .kerning(1.2)
                .padding(.vertical, Spacing.sp2)
                .padding(.horizontal, Spacing.sp4)
                .background(Capsule().fill(Palette.lemon2))
                .overlay(Capsule().strokeBorder(Palette.ink, lineWidth: 2))
                .rotationEffect(.degrees(-3))
            Text(winner.canonicalText)
                .typeStyle(Typography.h1)
                .fixedSize(horizontal: false, vertical: true)
            Text(Self.resultLabel(winner))
                .font(Fonts.hankenBold(17))
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity)
        .padding(Spacing.sp5)
        .background(shape.fill(Palette.mint))
        .overlay(shape.strokeBorder(Palette.ink, lineWidth: 3))
        .hardShadow(Shadows.m, shape: shape)
        .padding(.bottom, Spacing.sp3)
    }

    static func resultLabel(_ winner: YesterdayCluster) -> String {
        let votes = LiveCounter.voteCount(winner.submissionCount)
        let fraction = winner.finalPctOfTotal
        guard fraction >= 0.001, fraction <= 1 else { return votes }
        let percentage = fraction.formatted(.percent.precision(.fractionLength(0...1)))
        return String(localized: "\(percentage) of votes at close")
    }

    // MARK: - CTAs

    private var cta: some View {
        VStack(spacing: Spacing.sp3) { // gap 12
            if let card = ShareCard.revealVerdict(yesterday: yesterday) {
                shareButton(label: String(localized: "SHARE VERDICT + APP LINK"), background: Palette.pink) {
                    ShareCardPresenter.shared.share(card: card, questionId: yesterday.id)
                }
            }
            if calledIt, let card = ShareCard.revealCalledIt(yesterday: yesterday) {
                shareButton(label: String(localized: "★ SHARE WIN + APP LINK"), background: Palette.lemon2) {
                    ShareCardPresenter.shared.share(card: card, questionId: yesterday.id)
                }
            }
            Button(action: onComplete) {
                Text("Continue →")
                    .font(Fonts.hankenBold(17))
                    .foregroundColor(Palette.ink)
                    .padding(.vertical, Spacing.sp3) // paddingVertical 12
                    .frame(maxWidth: .infinity) // alignItems center
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, Spacing.sp4) // paddingVertical 16
        // DELIBERATE deviation from RN (which pads 16 and lets the floating
        // StickerTabBar cover "continue →" — an untappable exit is exactly
        // the 2.1(a) dead-end class this rebuild fixes): clear the pill so
        // the ONLY way out of the reveal stays reachable.
        .padding(.bottom, insets.bottom + 96)
        .frame(maxWidth: .infinity)     // width "100%"
    }

    /// Full-width pink/lemon pill (§1.5 shareBtn/crownBtn + shareLabel).
    /// Label family SpaceGrotesk_600 at RN's default 14 pt — the RN
    /// fontWeight "900" can't resolve inside a single-face custom family.
    private func shareButton(
        label: String,
        background: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(Fonts.spaceSemiBold(14))
                .kerning(1.1)
                .multilineTextAlignment(.center)
                .foregroundColor(Palette.ink)
                // RN paddings (24 / 14) sit INSIDE the 2pt border box.
                .padding(.horizontal, Spacing.sp5 + 2)
                .padding(.vertical, 14 + 2)
                .frame(maxWidth: .infinity)
                .background(Capsule().fill(background))
                .overlay(Capsule().strokeBorder(Palette.ink, lineWidth: 2))
                .hardShadow(Shadows.s, shape: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Shared sticker rows

/// Measure using the same width when placing and sizing multiline answers.
struct CenteredWrapLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let sizes = subviews.map { $0.sizeThatFits(width.isFinite ? ProposedViewSize(width: width, height: nil) : .unspecified) }
        let lineWidth = width.isFinite ? width : sizes.reduce(0) { $0 + $1.width }
        let frames = centeredStickerFrames(sizes, width: lineWidth)
        return CGSize(width: lineWidth, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let constraint = ProposedViewSize(width: bounds.width, height: nil)
        let sizes = subviews.map { $0.sizeThatFits(constraint) }
        let frames = centeredStickerFrames(sizes, width: bounds.width)
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: constraint)
        }
    }
}
