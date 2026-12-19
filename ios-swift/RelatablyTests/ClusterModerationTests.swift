import XCTest
@testable import Relatably

// MARK: - Recorder (shared ordered event log across store / report / onHidden)

@MainActor
private final class Recorder {
    private(set) var events: [String] = []
    func record(_ event: String) { events.append(event) }
}

// MARK: - Mock store

@MainActor
private final class MockModerationStore: ClusterModerationStoring {
    let recorder: Recorder
    var hideError: Error?

    private(set) var hidden: [(id: String, text: String)] = []

    init(recorder: Recorder) {
        self.recorder = recorder
    }

    nonisolated func hideCluster(id: String, text: String) throws {
        try MainActor.assumeIsolated {
            if let hideError { throw hideError }
            hidden.append((id: id, text: text))
            recorder.record("hide:\(id)")
        }
    }
}

// MARK: - Tests

@MainActor
final class ClusterModerationTests: XCTestCase {

    private var recorder: Recorder!
    private var store: MockModerationStore!
    private var reportPayloads: [ReportPayload] = []
    private var reportError: Error?
    private var owner = VoteOwner(userID: nil)

    override func setUp() {
        super.setUp()
        recorder = Recorder()
        store = MockModerationStore(recorder: recorder)
        reportPayloads = []
        reportError = nil
    }

    private func makeModeration() -> ClusterModeration {
        let moderation = ClusterModeration(
            store: store,
            deviceTokenProvider: DeviceTokenProvider(
                store: InMemoryStringStore(),
                makeToken: { "TEST-IFV" }
            ),
            currentOwner: { [weak self] in self?.owner ?? VoteOwner(userID: nil) },
            report: { [weak self] payload, owner in
                XCTAssertEqual(owner, self?.owner)
                self?.recorder.record("report:\(payload.targetId)")
                self?.reportPayloads.append(payload)
                if let error = self?.reportError { throw error }
            }
        )
        moderation.onHidden = { [weak self] id, _ in
            self?.recorder.record("onHidden:\(id)")
        }
        return moderation
    }

    private func testError(_ message: String) -> NSError {
        NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // MARK: - Sheet presentation

    func testOpenSheetPublishesTarget() {
        let moderation = makeModeration()
        XCTAssertNil(moderation.target)

        moderation.openSheet(id: "c1", text: "pumpkin spice latte")

        XCTAssertEqual(moderation.target?.id, "c1")
        XCTAssertEqual(moderation.target?.text, "pumpkin spice latte")
    }

    func testRevealTargetsTheActualWinnerAndCancelIsReversible() async throws {
        let winner = YesterdayCluster(id: "winner", canonicalText: "Tacos", submissionCount: 6,
                                      finalRank: 1, finalPctOfTotal: 0.6)
        let other = YesterdayCluster(id: "other", canonicalText: "Pizza", submissionCount: 4,
                                     finalRank: 3, finalPctOfTotal: 0.4)
        let reveal = Yesterday(id: "y", text: "Best food?", topClusters: [other, winner], selfClusterId: other.id)
        let moderation = makeModeration()
        owner = VoteOwner(userID: "first")
        moderation.openWinner(for: reveal)
        let selected = try XCTUnwrap(moderation.target)
        XCTAssertEqual(selected.id, winner.id)
        XCTAssertEqual(selected.text, winner.canonicalText)
        XCTAssertEqual(selected.owner, owner)

        moderation.target = nil
        XCTAssertFalse(moderation.isBusy)
        XCTAssertTrue(recorder.events.isEmpty)
        moderation.openWinner(for: reveal)
        XCTAssertEqual(moderation.target, selected)
        moderation.target = nil
        await moderation.reportAnswer(id: selected.id, text: selected.text, owner: selected.owner)
        XCTAssertEqual(recorder.events, ["hide:winner", "onHidden:winner", "report:winner"])
        XCTAssertTrue(moderation.isBusy)
        moderation.alert = nil
        XCTAssertFalse(moderation.isBusy)
    }

    func testHiddenWinnerHasNoFallbackModerationTarget() {
        let other = YesterdayCluster(id: "other", canonicalText: "Pizza", submissionCount: 4,
                                     finalRank: 2, finalPctOfTotal: 0.4)
        let reveal = Yesterday(id: "y", text: "Best food?", topClusters: [other], selfClusterId: other.id)
        let moderation = makeModeration()
        moderation.openWinner(for: reveal)
        XCTAssertNil(moderation.target)
        XCTAssertTrue(recorder.events.isEmpty)
    }

    func testSheetTitleWrapsClusterTextInDoubleQuotes() {
        XCTAssertEqual(ClusterModeration.sheetTitle(for: "Bitcoin"), "\"Bitcoin\"")
        XCTAssertEqual(
            ClusterModeration.sheetTitle(for: "pumpkin spice latte"),
            "\"pumpkin spice latte\""
        )
    }

    func testOptionLabelsExact() {
        XCTAssertEqual(ClusterModeration.cancelLabel, "Cancel")
        XCTAssertEqual(ClusterModeration.hideLabel, "Hide this answer")
        XCTAssertEqual(ClusterModeration.reportLabel, "Report this answer")
        XCTAssertEqual(ClusterModeration.blockHelpLabel, "How to block a player")
    }

    // MARK: - Hide (§7.3 doHide: local only, NO server call)

    func testHideUpdatesStoreFiresOnHiddenAndMakesNoReportCall() {
        let moderation = makeModeration()

        moderation.hide(id: "c1", text: "AI")

        XCTAssertEqual(store.hidden.count, 1)
        XCTAssertEqual(store.hidden.first?.id, "c1")
        XCTAssertEqual(store.hidden.first?.text, "AI")
        XCTAssertEqual(recorder.events, ["hide:c1", "onHidden:c1"])
        XCTAssertTrue(reportPayloads.isEmpty, "plain Hide must make NO server call")
        XCTAssertNil(moderation.alert)
    }

    func testHideFailureShowsCouldntHideAlertAndDoesNotFireOnHidden() {
        store.hideError = testError("disk full")
        let moderation = makeModeration()

        moderation.hide(id: "c1", text: "AI")

        XCTAssertEqual(moderation.alert?.title, "Couldn't hide")
        XCTAssertEqual(moderation.alert?.message, "Tap the answer to try again.")
        XCTAssertTrue(recorder.events.isEmpty)
        XCTAssertTrue(reportPayloads.isEmpty)
    }

    func testReportHidesFirstAndConfirmsOnlyAfterSuccess() async {
        let moderation = makeModeration()
        await moderation.reportAnswer(id: "c2", text: "Bitcoin", owner: owner)

        XCTAssertEqual(recorder.events, ["hide:c2", "onHidden:c2", "report:c2"])
        XCTAssertEqual(reportPayloads, [
            ReportPayload(targetType: .cluster, targetId: "c2", reason: nil, deviceToken: "TEST-IFV")
        ])
        XCTAssertEqual(moderation.alert?.title, "Report sent")
        XCTAssertTrue(moderation.alert?.message.contains("24 hours") == true)
        XCTAssertNil(moderation.alert?.retry)
        XCTAssertFalse(moderation.isReporting)
    }

    func testOfflineReportPreservesLocalHideAndRetriesOnlyItsRequest() async throws {
        reportError = testError("private diagnostic")
        let moderation = makeModeration()

        await moderation.reportAnswer(id: "c2", text: "Bitcoin", owner: owner)
        XCTAssertEqual(store.hidden.first?.id, "c2")
        XCTAssertEqual(recorder.events, ["hide:c2", "onHidden:c2", "report:c2"])
        XCTAssertEqual(moderation.alert?.title, "Couldn't confirm your report")
        XCTAssertFalse(try XCTUnwrap(moderation.alert?.message).contains("private diagnostic"))
        let pending = try XCTUnwrap(moderation.alert?.retry)
        XCTAssertTrue(moderation.isBusy)
        moderation.openSheet(id: "c3", text: "Other")
        XCTAssertNil(moderation.target)
        moderation.alert = nil
        reportError = nil

        await moderation.sendReport(pending)
        XCTAssertEqual(recorder.events, ["hide:c2", "onHidden:c2", "report:c2", "report:c2"])
        XCTAssertEqual(reportPayloads.count, 2)
        XCTAssertEqual(reportPayloads.first, reportPayloads.last)
        XCTAssertEqual(moderation.alert?.title, "Report sent")
        XCTAssertNil(moderation.alert?.retry)
    }

    func testCannotRetryAReportAsAnotherAccountOrAsAGuest() async throws {
        for original in [nil, "first"] as [String?] {
            owner = VoteOwner(userID: original)
            reportError = testError("offline")
            let moderation = makeModeration()
            let before = reportPayloads.count
            await moderation.reportAnswer(id: "c2", text: "Bitcoin", owner: owner)
            let pending = try XCTUnwrap(moderation.alert?.retry)
            XCTAssertEqual(pending.owner, owner)
            owner = VoteOwner(userID: original == nil ? "other" : nil)
            await moderation.sendReport(pending)
            XCTAssertEqual(reportPayloads.count, before + 1)
            XCTAssertNil(moderation.alert?.retry)
            XCTAssertEqual(moderation.alert?.title, "Account changed")
        }
    }

    func testLocalHideFailureStillAllowsReporting() async {
        store.hideError = testError("disk full")
        let moderation = makeModeration()
        await moderation.reportAnswer(id: "c2", text: "Bitcoin", owner: owner)
        XCTAssertEqual(recorder.events, ["report:c2"])
        XCTAssertEqual(moderation.alert?.title, "Report sent")
        XCTAssertTrue(moderation.alert?.message.contains("couldn't hide") == true)
    }

    func testBlockHelpExplainsBoardWithoutInventingAnAccount() {
        let moderation = makeModeration()
        moderation.explainBlock()
        XCTAssertTrue(moderation.alert?.message.contains("Board") == true)
        XCTAssertTrue(moderation.alert?.message.contains(BoardViewModel.blockLabel) == true)
        XCTAssertTrue(recorder.events.isEmpty)
        XCTAssertNil(moderation.alert?.retry)
    }
}
