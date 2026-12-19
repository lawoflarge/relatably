import XCTest
@testable import Relatably

// Task 13 — Archive list + detail VM tests per
// docs/superpowers/plans/rn-extraction/archive.md §3 (tab container state),
// §5 (detail state machine and hidden answers), §10 (test vectors).
//
// Load-bearing semantics:
// - Pagination appends (no dedupe — RN `[...prev, ...page.tiles]`), cursor
//   replaced each page, `next_cursor == null` ends pagination.
// - ONE loading flag gates BOTH the initial fetch and load-more (RN §3);
//   loadMore while loading is a no-op → no double-fetch.
// - Initial-load failure alerts "couldn't load archive"; pagination errors
//   are SILENT and retryable.
// - Hidden and unavailable answers never replace the real winner.

// MARK: - Mock ArchiveAPI

/// Scriptable ArchiveAPI double. All access happens on the main actor (the
/// VMs are @MainActor and their Tasks inherit that context), hence
/// @unchecked Sendable — same pattern as MockBoardAPI.
final class MockArchiveAPI: ArchiveAPI, @unchecked Sendable {

    var archiveResult: Result<ArchivePage, Error> = .success(ArchivePage(tiles: [], nextCursor: nil))
    /// Optional per-call override, indexed by call order (falls back to `archiveResult`).
    var archiveResultsByCall: [Result<ArchivePage, Error>] = []
    private(set) var archiveCursors: [String?] = []

    /// When true, fetchArchive suspends until `releaseArchiveGate()` — lets
    /// tests hold a load-more in flight.
    var gateArchive = false
    private var gate: CheckedContinuation<Void, Never>?

    func fetchArchive(cursor: String?) async throws -> ArchivePage {
        let index = archiveCursors.count
        archiveCursors.append(cursor)
        if gateArchive {
            await withCheckedContinuation { gate = $0 }
        }
        let chosen = index < archiveResultsByCall.count ? archiveResultsByCall[index] : archiveResult
        return try chosen.get()
    }

    func releaseArchiveGate() {
        gate?.resume()
        gate = nil
    }

    var detailResult: Result<ArchiveDetail, Error> = .failure(APIError.http(404))
    private(set) var detailQuestionIds: [String] = []

    func fetchArchiveDetail(questionId: String) async throws -> ArchiveDetail {
        detailQuestionIds.append(questionId)
        return try detailResult.get()
    }
}

// MARK: - Mock hidden store

final class MockArchiveHiddenStore: ArchiveHiddenReading, @unchecked Sendable {
    var hiddenIds: Set<String> = []
    func hiddenClusterIds() -> Set<String> { hiddenIds }
}

// MARK: - Fixtures (archive.md §10 test vectors)

private func tile(_ i: Int, top: [String] = ["a", "b", "c"]) -> ArchiveTile {
    ArchiveTile(
        questionId: "q-\(i)",
        questionText: "question \(i)?",
        verdictText: top.first ?? "",
        topClusters: top,
        createdAt: "2026-05-0\(9 - i)T00:00:00.000Z"
    )
}

private func page(_ indices: [Int], cursor: String?) -> ArchivePage {
    ArchivePage(tiles: indices.map { tile($0) }, nextCursor: cursor)
}

private let pisaEiffelDetail = ArchiveDetail(
    id: "q1",
    text: "what's the most overrated tourist trap?",
    createdAt: "2026-05-09T00:00:00.000Z",
    topClusters: [
        ArchiveDetailCluster(id: "c1", canonicalText: "Pisa Tower", submissionCount: 412, finalRank: 1, finalPctOfTotal: 0.31),
        ArchiveDetailCluster(id: "c2", canonicalText: "Eiffel Tower", submissionCount: 80, finalRank: 2, finalPctOfTotal: 0.06),
    ]
)

// MARK: - List VM tests

@MainActor
final class ArchiveViewModelTests: XCTestCase {

    private var api: MockArchiveAPI!

    override func setUp() {
        super.setUp()
        api = MockArchiveAPI()
    }

    private func makeVM() -> ArchiveViewModel {
        ArchiveViewModel(api: api)
    }

    // MARK: Initial load (§3 mount effect)

    func testBootLoadsFirstPageAndCursor() async {
        api.archiveResult = .success(page([0, 1], cursor: "c1"))
        let vm = makeVM()
        XCTAssertFalse(vm.loading, "RN loading inits false")
        await vm.boot().value
        XCTAssertEqual(api.archiveCursors, [nil], "initial fetch has no cursor")
        XCTAssertEqual(vm.tiles.map(\.questionId), ["q-0", "q-1"])
        XCTAssertEqual(vm.nextCursor, "c1")
        XCTAssertFalse(vm.loading)
        XCTAssertFalse(vm.showLoadError)
    }

    func testBootIfNeededBootsExactlyOnce() async {
        api.archiveResult = .success(page([0], cursor: nil))
        let vm = makeVM()
        vm.bootIfNeeded()
        vm.bootIfNeeded() // kept-alive tab re-appears → must NOT refetch
        await Task.yield()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(api.archiveCursors.count, 1)
    }

    func testBootFailureKeepsRetryAvailable() async {
        api.archiveResult = .failure(APIError.http(500))
        let vm = makeVM()
        await vm.boot().value
        XCTAssertTrue(vm.showLoadError)
        XCTAssertEqual(vm.tiles, [])
        XCTAssertNil(vm.nextCursor)
        XCTAssertFalse(vm.loading)
    }

    func testRetryAfterInitialArchiveError() async {
        api.archiveResultsByCall = [.failure(APIError.http(503)), .success(page([0], cursor: nil))]
        let vm = makeVM()
        await vm.boot().value
        XCTAssertTrue(vm.showLoadError)
        vm.refreshHiddenContent()
        XCTAssertTrue(vm.showLoadError)
        await vm.boot().value
        XCTAssertFalse(vm.showLoadError)
        XCTAssertEqual(vm.tiles.count, 1)
    }

    func testHiddenArchiveAnswerStaysHiddenOnReturnUntilRestored() throws {
        let suite = "ArchiveViewModelTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hidden = HiddenContentStore(defaults: defaults)
        let vm = makeVM()
        let round = tile(0, top: ["Tower", "Bridge"])
        hidden.hideCluster(id: "first", text: "Tower")
        vm.refreshHiddenContent(hidden)
        XCTAssertEqual(vm.visibleAnswers(for: round), ["Bridge"])
        XCTAssertNil(vm.visibleVerdict(for: round))
        XCTAssertNil(vm.shareCard(for: round))
        hidden.unhideCluster(id: "first")
        vm.refreshHiddenContent(hidden)
        XCTAssertEqual(vm.visibleAnswers(for: round), ["Tower", "Bridge"])
        XCTAssertEqual(vm.visibleVerdict(for: round), "Tower")
        XCTAssertNotNil(vm.shareCard(for: round))
    }

    func testRemovedWinnerIsNeverReplacedOrShared() {
        let vm = makeVM()
        let round = ArchiveTile(questionId: "q", questionText: "Question", verdictText: "",
                                topClusters: ["Second"], createdAt: "2026-12-01T00:00:00Z")
        XCTAssertEqual(vm.visibleAnswers(for: round), ["Second"])
        XCTAssertNil(vm.visibleVerdict(for: round))
        XCTAssertNil(vm.shareCard(for: round))
    }

    // MARK: Pagination (§3 onLoadMore verbatim)

    func testLoadMoreAppendsAndThreadsCursor() async {
        api.archiveResultsByCall = [
            .success(page([0, 1], cursor: "c1")),
            .success(page([2], cursor: "c2")),
        ]
        let vm = makeVM()
        await vm.boot().value

        await vm.loadMore().value

        XCTAssertEqual(api.archiveCursors, [nil, "c1"], "cursor threaded into the next fetch")
        XCTAssertEqual(vm.tiles.map(\.questionId), ["q-0", "q-1", "q-2"], "append-only, order preserved, no dedupe")
        XCTAssertEqual(vm.nextCursor, "c2", "cursor replaced each page")
        XCTAssertFalse(vm.loading)
    }

    func testFilteredPagesAdvanceTheCursorWithoutDroppingEarlierTiles() async {
        api.archiveResultsByCall = [
            .success(page([], cursor: "c1")),
            .success(page([0], cursor: "c2")),
            .success(page([], cursor: "c3")),
            .success(page([1], cursor: nil)),
        ]
        let vm = makeVM()
        await vm.boot().value
        XCTAssertTrue(vm.tiles.isEmpty)
        XCTAssertEqual(vm.nextCursor, "c1")
        await vm.loadMore().value
        await vm.loadMore().value
        XCTAssertEqual(vm.nextCursor, "c3")
        XCTAssertEqual(vm.tiles.map(\.questionId), ["q-0"])
        await vm.loadMore().value
        XCTAssertEqual(api.archiveCursors, [nil, "c1", "c2", "c3"])
        XCTAssertNil(vm.nextCursor)
        XCTAssertEqual(vm.tiles.map(\.questionId), ["q-0", "q-1"])
    }

    func testLoadMoreWithoutCursorIsANoOp() async {
        api.archiveResult = .success(page([0], cursor: nil)) // last page
        let vm = makeVM()
        await vm.boot().value

        await vm.loadMore().value

        XCTAssertEqual(api.archiveCursors.count, 1, "next_cursor == null ends pagination")
    }

    func testLoadMoreWhileLoadingIsANoOpNoDoubleFetch() async {
        api.archiveResultsByCall = [
            .success(page([0], cursor: "c1")),
            .success(page([1], cursor: nil)),
        ]
        let vm = makeVM()
        await vm.boot().value

        api.gateArchive = true
        let inFlight = vm.loadMore()
        await Task.yield() // let the fetch start and park on the gate
        let second = vm.loadMore() // loading == true → RN guard returns
        await second.value
        XCTAssertEqual(api.archiveCursors.count, 2, "no second fetch while one is in flight")

        api.gateArchive = false
        api.releaseArchiveGate()
        await inFlight.value
        XCTAssertEqual(vm.tiles.map(\.questionId), ["q-0", "q-1"], "the gated page appended exactly once")
        XCTAssertEqual(api.archiveCursors.count, 2)
    }

    func testLoadMoreErrorIsSilentAndRetryable() async {
        api.archiveResultsByCall = [
            .success(page([0], cursor: "c1")),
            .failure(APIError.http(500)),
            .success(page([1], cursor: nil)),
        ]
        let vm = makeVM()
        await vm.boot().value

        await vm.loadMore().value

        XCTAssertFalse(vm.showLoadError, "pagination errors are silent (no alert)")
        XCTAssertEqual(vm.tiles.map(\.questionId), ["q-0"], "tiles unchanged on error")
        XCTAssertEqual(vm.nextCursor, "c1", "cursor unchanged → user can retry")
        XCTAssertFalse(vm.loading)

        await vm.loadMore().value // scroll back down → retry works
        XCTAssertEqual(api.archiveCursors, [nil, "c1", "c1"])
        XCTAssertEqual(vm.tiles.map(\.questionId), ["q-0", "q-1"])
    }

    // MARK: Copy (byte-equal, §3/§4.2)

    func testListCopyIsVerbatim() {
        XCTAssertEqual(ArchiveViewModel.loadErrorTitle, "couldn't load archive")
        XCTAssertEqual(ArchiveView.emptyHeading, "fresh archive")
        XCTAssertEqual(
            ArchiveView.emptyBody,
            "Past questions and answers will appear here after the first reveal."
        )
        // Malformed dates fall back to an em dash.
        XCTAssertEqual(ArchiveView.dateTabFallback, "\u{2014}")
    }
}

// MARK: - Detail VM tests

@MainActor
final class ArchiveDetailViewModelTests: XCTestCase {

    private var api: MockArchiveAPI!
    private var store: MockArchiveHiddenStore!

    override func setUp() {
        super.setUp()
        api = MockArchiveAPI()
        store = MockArchiveHiddenStore()
    }

    private func makeVM(questionId: String = "q1") -> ArchiveDetailViewModel {
        ArchiveDetailViewModel(questionId: questionId, api: api, store: store)
    }

    // MARK: State machine (§5.1/§5.3)

    func testBootFetchesDetailAndReachesReady() async {
        api.detailResult = .success(pisaEiffelDetail)
        let vm = makeVM()
        XCTAssertEqual(vm.state, .loading)
        await vm.boot().value
        XCTAssertEqual(api.detailQuestionIds, ["q1"])
        XCTAssertEqual(vm.state, .ready(pisaEiffelDetail))
        XCTAssertEqual(vm.visibleClusters.map(\.canonicalText), ["Pisa Tower", "Eiffel Tower"])
        XCTAssertEqual(vm.verdict, "Pisa Tower", "headline = top VISIBLE cluster, not a server field")
    }

    func testFetchErrorReachesErrorState() async {
        api.detailResult = .failure(APIError.http(404)) // fetchArchiveDetail 404 THROWS
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.state, .error)
        XCTAssertEqual(vm.visibleClusters, [])
        api.detailResult = .success(pisaEiffelDetail)
        await vm.boot().value
        XCTAssertEqual(vm.verdict, "Pisa Tower")
    }

    func testEmptyClustersStayEmpty() async {
        api.detailResult = .success(ArchiveDetail(id: "q1", text: "q?", createdAt: "2026-05-09T00:00:00.000Z", topClusters: []))
        let vm = makeVM()
        await vm.boot().value
        XCTAssertTrue(vm.visibleClusters.isEmpty)
        XCTAssertTrue(vm.verdict.isEmpty)
    }

    func testHidingEveryAnswerDoesNotInsertFictionalAnswers() async {
        store.hiddenIds = ["c1", "c2"]
        api.detailResult = .success(pisaEiffelDetail)
        let vm = makeVM()
        await vm.boot().value
        XCTAssertTrue(vm.visibleClusters.isEmpty)
        XCTAssertTrue(vm.verdict.isEmpty)
        XCTAssertNil(ShareCard.archiveDetail(pisaEiffelDetail, hiding: vm.hiddenIds))
    }

    // MARK: Hidden filtering (§5.1 — loaded once on boot; §5.2 handleHidden)

    func testHiddenIdsFromStoreFilterRealClusters() async {
        store.hiddenIds = ["c2"]
        api.detailResult = .success(pisaEiffelDetail)
        let vm = makeVM()
        await vm.boot().value
        XCTAssertEqual(vm.visibleClusters.map(\.id), ["c1"])
    }

    func testHandleHiddenRemovesRowWithoutPromotingAnotherWinner() async {
        api.detailResult = .success(pisaEiffelDetail)
        let vm = makeVM()
        await vm.boot().value

        vm.handleHidden(id: "c1") // ClusterModeration.onHidden hook

        XCTAssertEqual(vm.visibleClusters.map(\.id), ["c2"])
        XCTAssertTrue(vm.verdict.isEmpty)
        XCTAssertEqual(vm.visibleClusters.first?.finalRank, 2)
        XCTAssertNil(ShareCard.archiveDetail(pisaEiffelDetail, hiding: vm.hiddenIds))
    }

    func testInvalidArchivedRowsCannotWinOrAppearOnACard() async {
        let invalid: [ArchiveDetailCluster] = [
            .init(id: "zero", canonicalText: "old", submissionCount: 0, finalRank: 1, finalPctOfTotal: 0),
            .init(id: "demo-1", canonicalText: "demo", submissionCount: 2, finalRank: 1, finalPctOfTotal: 0.4),
            .init(id: "empty", canonicalText: "  ", submissionCount: 2, finalRank: 1, finalPctOfTotal: 0.4),
            .init(id: "out", canonicalText: "bad", submissionCount: 3, finalRank: 1, finalPctOfTotal: 1.5)
        ]
        let detail = ArchiveDetail(id: "q1", text: "q?", createdAt: pisaEiffelDetail.createdAt, topClusters: invalid)
        api.detailResult = .success(detail)
        let vm = makeVM()
        await vm.boot().value
        XCTAssertTrue(vm.visibleClusters.isEmpty)
        XCTAssertTrue(vm.verdict.isEmpty)
        XCTAssertNil(ShareCard.archiveDetail(detail, hiding: []))
    }

    // MARK: Formatting (§5.4 — pct `toFixed(1)`, date `toLocaleDateString`)

    func testPctLabelFormatsToOneDecimal() {
        XCTAssertEqual(ArchiveDetailViewModel.pctLabel(0.31), "31.0%")
        XCTAssertEqual(ArchiveDetailViewModel.pctLabel(0.06), "6.0%")
        XCTAssertEqual(ArchiveDetailViewModel.pctLabel(DEMO_ARCHIVE_CLUSTERS[0].finalPctOfTotal), "22.6%") // 47/208
    }

    func testFormatDateUsesNumericFullYearInDeviceLocale() {
        // JS toLocaleDateString renders the FULL year ("5/9/2026"), unlike
        // DateFormatter .short ("5/9/26") — localized Mdyyyy template.
        let us = Locale(identifier: "en_US")
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(ArchiveDetailViewModel.formatDate(iso: "2026-05-09T00:00:00.000Z", locale: us, timeZone: utc), "5/9/2026")
        // Non-fractional ISO also parses.
        XCTAssertEqual(ArchiveDetailViewModel.formatDate(iso: "2026-05-09T00:00:00Z", locale: us, timeZone: utc), "5/9/2026")
        // JS `new Date(garbage).toLocaleDateString()` → "Invalid Date".
        XCTAssertEqual(ArchiveDetailViewModel.formatDate(iso: "garbage", locale: us, timeZone: utc), "Invalid Date")
    }

    // MARK: Copy (byte-equal, §5.3/§5.4 — ⋯ is U+22EF, … is U+2026)

    func testDetailCopyIsVerbatim() {
        XCTAssertEqual(ArchiveDetailView.loadingLabel, "loading\u{2026}")
        XCTAssertEqual(ArchiveDetailView.errorText, "couldn't load this archive entry.")
        XCTAssertEqual(ArchiveDetailView.modHint, "Tap \u{22EF} on any answer to hide or report it")
        XCTAssertEqual(ArchiveDetailView.modDots, "\u{22EF}")
        XCTAssertEqual(ArchiveDetailView.shareLabel, "SHARE")
    }
}
