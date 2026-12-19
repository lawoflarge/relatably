import XCTest
import SwiftUI
@testable import Relatably

@MainActor
final class ShareCardTests: XCTestCase {
    private let question = "Which building is overrated?"
    private let winner = YesterdayCluster(id: "first", canonicalText: "Tower", submissionCount: 6,
                                          finalRank: 1, finalPctOfTotal: 0.6)
    private let third = YesterdayCluster(id: "third", canonicalText: "Bridge", submissionCount: 1,
                                         finalRank: 3, finalPctOfTotal: 0.1)
    private let todaysTakeCard = ShareCard.todaysTake(
        questionText: "Which building is overrated?", userAnswer: "Tower", date: "2026-07-02"
    )
    private let verdictCard = ShareCard.verdict(
        verdictText: "Tower", satellites: ["Bridge"], userRank: 3, date: ""
    )
    private let calledItCard = ShareCard.calledIt(verdictText: "Tower", clusterCount: 6)

    @MainActor
    private final class Recorder: ShareAPI {
        var requests: [ShareTrackRequest] = []
        var tracked: XCTestExpectation?
        var failTracking = false
        let image = UIImage()
        var presentedImage: UIImage?
        var link: URL?
        var presentationCount = 0
        var finish: ShareCardPresenter.Completion?

        func trackShare(_ request: ShareTrackRequest) async throws -> ShareTrackResponse {
            requests.append(request)
            tracked?.fulfill()
            if failTracking { throw APIError.http(503) }
            return ShareTrackResponse(referralCode: "never-shared")
        }

        func presenter(renderFails: Bool = false) -> ShareCardPresenter {
            ShareCardPresenter(
                api: self,
                renderImage: { _ in renderFails ? nil : self.image },
                presentSheet: { image, url, finish in
                    self.presentationCount += 1
                    self.presentedImage = image
                    self.link = url
                    self.finish = finish
                }
            )
        }
    }

    func testNativeSheetUsesOnlyAnImageAndTheFixedAppStoreURLBeforeAnyTracking() async {
        for card in [todaysTakeCard, verdictCard, calledItCard] {
            let recorder = Recorder()
            let tracked = expectation(description: "One completed share")
            recorder.tracked = tracked
            let presenter = recorder.presenter()
            presenter.share(card: card, questionId: "private-question")
            XCTAssertEqual(presenter.activeShares, 1)
            XCTAssertTrue(recorder.requests.isEmpty)
            XCTAssertTrue(recorder.presentedImage === recorder.image)
            XCTAssertEqual(recorder.link?.absoluteString,
                           "https://apps.apple.com/app/id6768082631?pt=128877661&ct=relatably_share&mt=8")
            recorder.finish?(true)
            recorder.finish?(true)
            XCTAssertEqual(presenter.activeShares, 0)
            await fulfillment(of: [tracked], timeout: 1)
            XCTAssertEqual(recorder.requests, [
                ShareTrackRequest(bannerType: card.bannerType, questionId: "private-question", shareTarget: .system)
            ])
        }
    }

    func testCancellationAndRepeatedTapDoNotRecordAShare() async {
        let recorder = Recorder()
        let tracked = expectation(description: "No canceled activities tracked")
        tracked.isInverted = true
        recorder.tracked = tracked
        let presenter = recorder.presenter()
        presenter.share(card: todaysTakeCard, questionId: "q")
        presenter.share(card: verdictCard, questionId: "another")
        XCTAssertEqual(recorder.presentationCount, 1)
        recorder.finish?(false)
        recorder.finish?(true)
        XCTAssertEqual(presenter.activeShares, 0)
        await fulfillment(of: [tracked], timeout: 0.1)
        XCTAssertTrue(recorder.requests.isEmpty)
    }

    func testTrackingFailureCannotBlockPresentationOrHoldTheNextSheet() async {
        let recorder = Recorder()
        let tracked = expectation(description: "Attempted after completion")
        recorder.tracked = tracked
        recorder.failTracking = true
        let presenter = recorder.presenter()
        presenter.share(card: verdictCard, questionId: "q")
        XCTAssertEqual(recorder.presentationCount, 1)
        recorder.finish?(true)
        presenter.share(card: todaysTakeCard, questionId: "today")
        XCTAssertEqual(recorder.presentationCount, 2)
        recorder.finish?(false)
        await fulfillment(of: [tracked], timeout: 1)
        XCTAssertEqual(recorder.requests.count, 1)
        XCTAssertEqual(presenter.activeShares, 0)
    }

    func testMissingOrUnexpectedCampaignCannotPresentOrTrack() {
        let recorder = Recorder()
        for url in [nil, URL(string: "https://example.com/"), URL(string: "https://apps.apple.com/app/id1")] {
            let presenter = ShareCardPresenter(
                api: recorder,
                campaignURL: url,
                renderImage: { _ in XCTFail("Invalid link should stop before rendering"); return nil },
                presentSheet: { _, _, _ in XCTFail("Invalid link presented") }
            )
            presenter.share(card: todaysTakeCard, questionId: "q")
            XCTAssertEqual(presenter.activeShares, 0)
            XCTAssertTrue(recorder.requests.isEmpty)
        }
    }

    func testRenderFailureOrDemoQuestionDoesNotPresentOrTrack() {
        let recorder = Recorder()
        let presenter = recorder.presenter(renderFails: true)
        presenter.share(card: todaysTakeCard, questionId: "q")
        recorder.presenter().share(card: verdictCard, questionId: DEMO_QUESTION.id)
        XCTAssertEqual(recorder.presentationCount, 0)
        XCTAssertTrue(recorder.requests.isEmpty)
        XCTAssertEqual(presenter.activeShares, 0)
    }

    func testThirdAfterHiddenSecondKeepsItsActualRankEvenOutOfOrder() {
        for visible in [[winner, third], [third, winner]] {
            let result = Yesterday(id: "q", text: question, topClusters: visible, selfClusterId: third.id)
            XCTAssertEqual(ShareCard.revealVerdict(yesterday: result), verdictCard)
            XCTAssertNil(ShareCard.revealCalledIt(yesterday: result))
        }
    }

    func testAnonymousOrUnknownAnswerNeverGetsInventedRank() {
        let ids: [String?] = [nil, "outside-the-list"]
        for id in ids {
            let result = Yesterday(id: "q", text: question, topClusters: [winner, third], selfClusterId: id)
            XCTAssertEqual(ShareCard.revealVerdict(yesterday: result),
                           .verdict(verdictText: "Tower", satellites: ["Bridge"], userRank: nil, date: ""))
            XCTAssertNil(ShareCard.revealCalledIt(yesterday: result))
        }
    }

    func testOnlyTheActualWinnerCanClaimTheWinningAnswer() {
        let result = Yesterday(id: "q", text: question, topClusters: [winner, third], selfClusterId: winner.id)
        XCTAssertEqual(ShareCard.revealCalledIt(yesterday: result), calledItCard)
        let hidden = Yesterday(id: "q", text: question, topClusters: [third], selfClusterId: winner.id)
        XCTAssertNil(ShareCard.revealVerdict(yesterday: hidden))
        XCTAssertNil(ShareCard.revealCalledIt(yesterday: hidden))
    }

    func testArchiveSharesOmitHiddenAnswersAndDoNotPromoteRunnersUp() {
        let tile = ArchiveTile(questionId: "q", questionText: question, verdictText: "Tower",
                               topClusters: ["Tower", "Bridge"], createdAt: "2026-05-01T00:00:00Z")
        XCTAssertNil(ShareCard.archiveTile(tile, hiding: ["Tower"]))
        XCTAssertEqual(ShareCard.archiveTile(tile, hiding: ["Bridge"]),
                       .verdict(verdictText: "Tower", satellites: [], userRank: nil,
                                date: ArchiveDetailViewModel.formatDate(iso: tile.createdAt)))
        let detail = ArchiveDetail(id: "q", text: question, createdAt: tile.createdAt, topClusters: [
            ArchiveDetailCluster(id: "first", canonicalText: "Tower", submissionCount: 6, finalRank: 1, finalPctOfTotal: 0.6),
            ArchiveDetailCluster(id: "third", canonicalText: "Bridge", submissionCount: 1, finalRank: 3, finalPctOfTotal: 0.1)
        ])
        XCTAssertNil(ShareCard.archiveDetail(detail, hiding: ["first"]))
        XCTAssertEqual(ShareCard.archiveDetail(detail, hiding: ["third"]), ShareCard.archiveTile(tile, hiding: ["Bridge"]))
    }

    // MARK: - Wordcloud dateLabel (wordcloud.md: toISOString().slice(0,10) = UTC)

    func testWordcloudDateLabelIsUTCCalendarDate() {
        XCTAssertEqual(WordcloudView.dateLabel(now: Date(timeIntervalSince1970: 0)), "1970-01-01")
        // 2026-07-02T23:30:00Z — UTC date regardless of device timezone.
        XCTAssertEqual(WordcloudView.dateLabel(now: Date(timeIntervalSince1970: 1_783_035_000)), "2026-07-02")
    }

    // MARK: - ImageRenderer output (§4: 1080×1920 9:16 story, rendered @3x)

    func testRendererProducesExpectedAspectPerBannerType() throws {
        for card in [todaysTakeCard, verdictCard, calledItCard] {
            let image = try XCTUnwrap(ShareCardPresenter.renderCardImage(card))
            XCTAssertEqual(image.size.width * image.scale, 3240, accuracy: 1, "width for \(card.bannerType)")
            XCTAssertEqual(image.size.height * image.scale, 5760, accuracy: 1, "height for \(card.bannerType)")
            XCTAssertEqual(image.size.width / image.size.height, 0.5625, accuracy: 0.001)
        }
    }

    // Keep visual checks in the test result bundle so tests leave the checkout clean.
    func testWriteVerificationCardPNGs() throws {
        for card in [todaysTakeCard, verdictCard, calledItCard] {
            let renderer = ImageRenderer(content: card.cardView)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.uiImage)
            let attachment = XCTAttachment(image: image)
            attachment.name = card.bannerType.rawValue
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
