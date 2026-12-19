import Foundation
import SwiftUI
import UIKit

// Share exactly the selected card and one public App Store link. The image
// stays in memory. Nothing is sent to our API before a completed activity.

enum ShareCard: Equatable {
    case todaysTake(questionText: String, userAnswer: String, date: String)
    case verdict(verdictText: String, satellites: [String], userRank: Int?, date: String)
    case calledIt(verdictText: String, clusterCount: Int)

    var bannerType: BannerType {
        switch self {
        case .todaysTake: return .todaysTake
        case .verdict: return .verdict
        case .calledIt: return .calledIt
        }
    }

    static let width: CGFloat = 1080
    static let height: CGFloat = 1920

    @MainActor @ViewBuilder
    var cardView: some View {
        switch self {
        case .todaysTake(let questionText, let userAnswer, let date):
            ShareCardTodaysTakeView(questionText: questionText, userAnswer: userAnswer, date: date)
        case .verdict(let verdictText, let satellites, let userRank, let date):
            ShareCardVerdictView(verdictText: verdictText, satellites: satellites, userRank: userRank, date: date)
        case .calledIt(let verdictText, let clusterCount):
            ShareCardCalledItView(verdictText: verdictText, clusterCount: clusterCount)
        }
    }
}

extension Yesterday {
    /// Reveal, moderation and sharing must all refer to the same visible winner.
    var visibleWinner: YesterdayCluster? {
        topClusters.first {
            $0.finalRank == 1 && $0.submissionCount > 0 && !$0.id.isEmpty && !$0.id.hasPrefix("demo-")
                && !$0.canonicalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

extension ShareCard {
    /// Hides can leave gaps in the ranking. Retain the server's actual final rank.
    static func revealVerdict(yesterday: Yesterday) -> ShareCard? {
        let clusters = yesterday.topClusters.filter {
            $0.submissionCount > 0 && $0.finalRank > 0 && !$0.id.hasPrefix("demo-") && !$0.canonicalText.isEmpty
        }
        guard let winner = yesterday.visibleWinner else { return nil }
        return .verdict(
            verdictText: winner.canonicalText,
            satellites: clusters.filter { $0.finalRank > 1 }.sorted { $0.finalRank < $1.finalRank }
                .prefix(6).map(\.canonicalText),
            userRank: clusters.first { $0.id == yesterday.selfClusterId }?.finalRank,
            date: ""
        )
    }

    static func revealCalledIt(yesterday: Yesterday) -> ShareCard? {
        guard let winner = yesterday.visibleWinner, winner.id == yesterday.selfClusterId else { return nil }
        return .calledIt(verdictText: winner.canonicalText, clusterCount: winner.submissionCount)
    }

    @MainActor static func archiveDetail(_ detail: ArchiveDetail, hiding hidden: Set<String>) -> ShareCard? {
        let clusters = detail.topClusters.filter { $0.canDisplay && !hidden.contains($0.id) }
        guard let winner = clusters.first(where: { $0.finalRank == 1 }), !winner.canonicalText.isEmpty else { return nil }
        return .verdict(
            verdictText: winner.canonicalText,
            satellites: clusters.filter { $0.finalRank > 1 }.sorted { $0.finalRank < $1.finalRank }
                .prefix(6).map(\.canonicalText),
            userRank: nil,
            date: ArchiveDetailViewModel.formatDate(iso: detail.createdAt)
        )
    }

    /// The archive tile has texts only. Avoid sharing a hidden answer even
    /// when its ID isn't available here. Never infer a personal rank.
    @MainActor static func archiveTile(_ tile: ArchiveTile, hiding hiddenTexts: Set<String>) -> ShareCard? {
        let winner = tile.verdictText
        guard !winner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              winner == tile.topClusters.first, !hiddenTexts.contains(winner) else { return nil }
        return .verdict(
            verdictText: winner,
            satellites: Array(tile.topClusters.dropFirst().filter { !hiddenTexts.contains($0) }.prefix(6)),
            userRank: nil,
            date: ArchiveDetailViewModel.formatDate(iso: tile.createdAt)
        )
    }
}

protocol ShareAPI {
    func trackShare(_ request: ShareTrackRequest) async throws -> ShareTrackResponse
}

extension APIClient: ShareAPI {}

@MainActor
final class ShareCardPresenter {
    typealias Completion = @MainActor (Bool) -> Void
    typealias Present = @MainActor (UIImage, URL, @escaping Completion) -> Void

    static let shared = ShareCardPresenter()
    nonisolated static let appStoreLink = URL(string: "https://apps.apple.com/app/id6768082631?pt=128877661&ct=relatably_share&mt=8")

    @Published private(set) var activeShares = 0

    private let api: ShareAPI
    private let campaignURL: URL?
    private let renderImage: @MainActor (ShareCard) -> UIImage?
    private let presentSheet: Present

    init(
        api: ShareAPI = APIClient(),
        campaignURL: URL? = ShareCardPresenter.appStoreLink,
        renderImage: (@MainActor (ShareCard) -> UIImage?)? = nil,
        presentSheet: Present? = nil
    ) {
        self.api = api
        self.campaignURL = campaignURL
        self.renderImage = renderImage ?? Self.renderCardImage
        self.presentSheet = presentSheet ?? Self.presentActivitySheet
    }

    /// The native activity owns the busy state. A completed share is not an install.
    func share(card: ShareCard, questionId: String) {
        guard activeShares == 0, !questionId.isEmpty, !questionId.hasPrefix("demo-"),
              let campaignURL, campaignURL == Self.appStoreLink,
              campaignURL.scheme == "https", campaignURL.host == "apps.apple.com",
              let image = renderImage(card) else { return }
        let event = ShareTrackRequest(bannerType: card.bannerType, questionId: questionId, shareTarget: .system)
        activeShares = 1
        var finished = false
        presentSheet(image, campaignURL) { [weak self] completed in
            guard let self, !finished else { return }
            finished = true
            self.activeShares = 0
            guard completed else { return }
            // Anonymous even if someone signs in or out while the sheet is open.
            // Ignore the legacy referral code and any tracking failure.
            Task { [api = self.api] in _ = try? await api.trackShare(event) }
        }
    }

    static func renderCardImage(_ card: ShareCard) -> UIImage? {
        let renderer = ImageRenderer(content: card.cardView)
        renderer.scale = 3
        return renderer.uiImage
    }

    private static func presentActivitySheet(image: UIImage, link: URL, finish: @escaping Completion) {
        guard let top = topmostViewController(), top.viewIfLoaded?.window != nil,
              !top.isBeingPresented, !top.isBeingDismissed,
              !(top is UIAlertController), !(top is UIActivityViewController) else {
            finish(false)
            return
        }
        let sheet = UIActivityViewController(activityItems: [image, link], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, completed, _, error in
            let success = completed && error == nil
            Task { @MainActor in finish(success) }
        }
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        }
        top.present(sheet, animated: true)
    }

    private static func topmostViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
        var top = windows.first { $0.isKeyWindow }?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

// MARK: - Card chrome shared by verdict + today's-take (§4.1/§4.3 header)

private struct ShareCardHeader: View {
    let date: String

    var body: some View {
        HStack(alignment: .center) {
            Text("RELATABLY")
                .font(Fonts.bagel(56))
                .kerning(2)
                .foregroundColor(Palette.ink)
            Spacer(minLength: 0)
            Text(date)
                .font(Fonts.hankenBold(36))
                .foregroundColor(Palette.inkSoft)
        }
    }
}

// MARK: - ShareCardVerdict

struct ShareCardVerdictView: View {
    let verdictText: String
    let satellites: [String]
    let userRank: Int?
    let date: String

    var body: some View {
        // RN root: space-between over the five children.
        VStack(alignment: .leading, spacing: 0) {
            ShareCardHeader(date: date)
            Spacer(minLength: 0)
            headerStrip
            Spacer(minLength: 0)
            verdictLine
            Spacer(minLength: 0)
            satellitesRow
            Spacer(minLength: 0)
            rankLine
        }
        .padding(96)
        .frame(width: ShareCard.width, height: ShareCard.height)
        .background(Palette.cream)
    }

    private var headerStrip: some View {
        Text("TOP ANSWER")
            .font(Fonts.hankenBold(36))
            .kerning(2)
            .foregroundColor(Palette.cream)
            .padding(.horizontal, 32)
            .padding(.vertical, 20)
            .background(RoundedRectangle(cornerRadius: 12).fill(Palette.ink))
    }

    private var verdictLine: some View {
        Text(verdictText.uppercased())
            .font(Fonts.bagel(144))
            .kerning(4)
            .foregroundColor(Palette.pink)
            .multilineTextAlignment(.leading)
            .lineLimit(5)
            .minimumScaleFactor(0.27)
            // Hard sticker text shadow: ink, offset (6,6), zero blur.
            .shadow(color: Palette.ink, radius: 0, x: 6, y: 6)
            .rotationEffect(.degrees(-2))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var satellitesRow: some View {
        // RN: `topClusters.slice(0, 6)` — the view itself caps at 6.
        WrapLayout(spacing: 24) {
            ForEach(Array(satellites.prefix(6).enumerated()), id: \.offset) { _, satellite in
                Text(satellite)
                    .font(Fonts.hankenBold(40))
                    .foregroundColor(Palette.inkSoft)
                    .lineLimit(1)
                    .frame(maxWidth: 848, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rankLine: some View {
        Text(rankText)
            .font(Fonts.hankenBold(40))
            .foregroundColor(Palette.ink)
    }

    private var rankText: String {
        if let userRank { return "My answer ranked #\(userRank)." }
        return "What would you have picked?"
    }
}

// MARK: - ShareCardCalledIt — winner brag card (§4.2)

struct ShareCardCalledItView: View {
    let verdictText: String
    let clusterCount: Int

    /// §7.11: hard-locked en-US grouping ("412,381") regardless of locale.
    private static let countFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            badge
                .padding(.bottom, 64)
            Text(verdictText.uppercased())
                .font(Fonts.bagel(144))
                .kerning(4)
                .foregroundColor(Palette.ink)
                .multilineTextAlignment(.center)
                .lineLimit(7)
                .minimumScaleFactor(0.27)
                .shadow(color: Palette.inkSoft, radius: 0, x: 4, y: 4)
                .padding(.bottom, 64)
            Text(clusterCount == 1 ? "1 vote" : "\(formattedCount) votes")
                .font(Fonts.hankenBold(40))
                .foregroundColor(Palette.inkSoft)
                .multilineTextAlignment(.center)
                .padding(.vertical, 32)
            Text("RELATABLY")
                .font(Fonts.hankenBold(32))
                .kerning(2)
                .foregroundColor(Palette.inkSoft)
                .padding(.top, 96)
        }
        .padding(96)
        .frame(width: ShareCard.width, height: ShareCard.height)
        .background(Palette.lemon2)
    }

    private var badge: some View {
        Text("★ I CALLED IT ★")
            .font(Fonts.bagel(56))
            .kerning(2)
            .foregroundColor(Palette.cream)
            .padding(.horizontal, 48)
            .padding(.vertical, 24)
            .background(Capsule().fill(Palette.ink))
            .hardShadow(Shadows.m, shape: Capsule())
    }

    private var formattedCount: String {
        Self.countFormatter.string(from: NSNumber(value: clusterCount)) ?? String(clusterCount)
    }
}

// MARK: - ShareCardTodaysTake — pre-reveal answer card (§4.3)

struct ShareCardTodaysTakeView: View {
    let questionText: String
    let userAnswer: String
    let date: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShareCardHeader(date: date)
            Spacer(minLength: 0)
            Text("MY TAKE")
                .font(Fonts.hankenBold(40))
                .kerning(1)
                .foregroundColor(Palette.inkSoft)
                .padding(.top, 96)
            Spacer(minLength: 0)
            Text(questionText)
                .typeStyle(TypeStyle(family: Fonts.bagelFatOne, size: 64, lineHeight: 80))
                .foregroundColor(Palette.ink)
                .lineLimit(5)
                .minimumScaleFactor(0.5)
            Spacer(minLength: 0)
            answerBox
        }
        .padding(96)
        .frame(width: ShareCard.width, height: ShareCard.height)
        .background(Palette.cream)
    }

    private var answerBox: some View {
        Text(userAnswer.uppercased())
            .font(Fonts.bagel(96))
            .kerning(2)
            .foregroundColor(Palette.pink)
            .multilineTextAlignment(.center)
            .lineLimit(10)
            .minimumScaleFactor(0.23)
            // RN padding 64 sits INSIDE the 6pt border box.
            .padding(64 + 6)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: Radii.xl).fill(Palette.cream2))
            .overlay(RoundedRectangle(cornerRadius: Radii.xl).strokeBorder(Palette.ink, lineWidth: 6))
            .hardShadow(Shadows.l, shape: RoundedRectangle(cornerRadius: Radii.xl))
    }
}

// MARK: - IconShare (§3.3: 3-node share glyph, 24×24 viewBox, strokes only)

struct IconShare: View {
    var size: CGFloat = 16
    var color: Color = Palette.ink

    var body: some View {
        Canvas { context, canvasSize in
            let s = canvasSize.width / 24
            var circles = Path()
            for center in [CGPoint(x: 6, y: 12), CGPoint(x: 18, y: 6), CGPoint(x: 18, y: 18)] {
                circles.addEllipse(in: CGRect(
                    x: (center.x - 2.5) * s,
                    y: (center.y - 2.5) * s,
                    width: 5 * s,
                    height: 5 * s
                ))
            }
            context.stroke(circles, with: .color(color), lineWidth: 2 * s)
            var lines = Path()
            lines.move(to: CGPoint(x: 8 * s, y: 11 * s))
            lines.addLine(to: CGPoint(x: 16 * s, y: 7 * s))
            lines.move(to: CGPoint(x: 8 * s, y: 13 * s))
            lines.addLine(to: CGPoint(x: 16 * s, y: 17 * s))
            context.stroke(
                lines,
                with: .color(color),
                style: StrokeStyle(lineWidth: 2 * s, lineCap: .square)
            )
        }
        .frame(width: size, height: size)
    }
}

// MARK: - ShareButtonView (§3.1/§3.2: mint pill, icon + label)

struct ShareButtonView: View {
    var label: String = "SHARE"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.sp2) { // gap 8
                IconShare(size: 16, color: Palette.ink)
                VStack(spacing: 1) {
                    Text(label)
                        .font(Fonts.hankenBold(13))
                        .kerning(0.5)
                    Text("Card + App Store link")
                        .font(Fonts.hankenBold(11))
                }
                .foregroundColor(Palette.ink)
            }
            .padding(.horizontal, Spacing.sp4) // 16
            .padding(.vertical, Spacing.sp2)   // 8
            .frame(minHeight: 44)
            .background(Capsule().fill(Palette.mint))
            .overlay(Capsule().strokeBorder(Palette.ink, lineWidth: 2))
            .hardShadow(Shadows.s, shape: Capsule())
        }
        .buttonStyle(.plain)
    }
}
