import XCTest
@testable import Relatably

/// The bucket and rotation fixtures use the original JavaScript values.
final class WordcloudMathTests: XCTestCase {

    // MARK: - sizeBucket (§8 table)

    func testSizeBucketVectors() {
        XCTAssertEqual(sizeBucket(count: 3204, maxCount: 3204), .xl) // r = 1.0
        XCTAssertEqual(sizeBucket(count: 2723, maxCount: 3204), .xl) // r ≈ 0.8499 ≥ 0.84 (code says 0.84, not the test title's 0.85)
        XCTAssertEqual(sizeBucket(count: 1892, maxCount: 3204), .l)  // r ≈ 0.590
        XCTAssertEqual(sizeBucket(count: 987, maxCount: 3204), .m)   // r ≈ 0.308
        XCTAssertEqual(sizeBucket(count: 389, maxCount: 3204), .s)   // r ≈ 0.121
        XCTAssertEqual(sizeBucket(count: 18, maxCount: 3204), .xs)   // r ≈ 0.0056
        XCTAssertEqual(sizeBucket(count: 0, maxCount: 0), .xs)       // degenerate guard
    }

    func testSizeBucketThresholdEdges() {
        // Exactly AT each threshold → the ≥ comparison includes it (upper bucket).
        XCTAssertEqual(sizeBucket(count: 84, maxCount: 100), .xl) // r == 0.84
        XCTAssertEqual(sizeBucket(count: 40, maxCount: 100), .l)  // r == 0.40
        XCTAssertEqual(sizeBucket(count: 20, maxCount: 100), .m)  // r == 0.20
        XCTAssertEqual(sizeBucket(count: 8, maxCount: 100), .s)   // r == 0.08
        // Just BELOW each threshold → lower bucket.
        XCTAssertEqual(sizeBucket(count: 839, maxCount: 1000), .l) // r = 0.839 < 0.84
        XCTAssertEqual(sizeBucket(count: 399, maxCount: 1000), .m) // r = 0.399 < 0.40
        XCTAssertEqual(sizeBucket(count: 199, maxCount: 1000), .s) // r = 0.199 < 0.20
        XCTAssertEqual(sizeBucket(count: 79, maxCount: 1000), .xs) // r = 0.079 < 0.08
    }

    func testSizeBucketDegenerateGuards() {
        XCTAssertEqual(sizeBucket(count: 5, maxCount: -3), .xs) // maxCount <= 0
        XCTAssertEqual(sizeBucket(count: 0, maxCount: 10), .xs) // r = 0
    }

    func testFontPx() {
        // clusterSizePx: xl→44, l→30, m→22, s→16, xs→13.
        XCTAssertEqual(SizeBucket.xl.fontPx, 44)
        XCTAssertEqual(SizeBucket.l.fontPx, 30)
        XCTAssertEqual(SizeBucket.m.fontPx, 22)
        XCTAssertEqual(SizeBucket.s.fontPx, 16)
        XCTAssertEqual(SizeBucket.xs.fontPx, 13)
    }

    // MARK: - FNV-1a hash (§8 hash column)

    func testHashVectors() {
        let vectors: [(id: String, hash: UInt32)] = [
            ("c_ai", 1673859815),
            ("c_tiktok", 277938010),
            ("c_x", 35367296),
            ("c_y", 18589676),
            ("c_z", 68922532),
            ("abc", 440920332),
            ("long-id-with-stuff", 3590953712),
            ("demo-cl-1", 2263043099),
            ("demo-cl-2", 2279820718),
            ("demo-cl-3", 2296598337),
        ]
        for v in vectors {
            XCTAssertEqual(fnv1aHashJS(v.id), v.hash, "hash of \(v.id)")
        }
    }

    func testHashUsesJSFloat64MultiplyNotWrappingMultiply() {
        // JS multiplies in Float64 (low bits lost above 2^53) before `>>> 0`; a UInt32
        // `&*` port diverges on essentially EVERY id. Canary: "abc" — exact 32-bit
        // wrapping FNV-1a gives 440920331, the shipped JS gives 440920332.
        XCTAssertEqual(fnv1aHashJS("abc"), 440920332)
        XCTAssertNotEqual(fnv1aHashJS("abc"), 440920331)
    }

    func testHashUsesUTF16CodeUnits() {
        // JS charCodeAt = UTF-16 code unit (surrogate pairs count as 2 units).
        // Values computed by executing the JS hash on these ids.
        XCTAssertEqual(fnv1aHashJS("café"), 818999275)
        XCTAssertEqual(fnv1aHashJS("café🙂"), 815979744)
        XCTAssertEqual(fnv1aHashJS("über-id"), 137782036)
    }

    // MARK: - stickerRotation (§8 rotation column)

    func testRotationVectors() {
        let vectors: [(id: String, rotation: Double)] = [
            ("c_ai", -2.04),
            ("c_tiktok", -3.82),
            ("c_x", -0.99),
            ("c_y", 2.25),
            ("c_z", 0.51),
            ("abc", 1.0),
            ("long-id-with-stuff", -0.28),
            ("demo-cl-1", 1.45),
            ("demo-cl-2", -1.79),
            ("demo-cl-3", 2.96),
        ]
        for v in vectors {
            XCTAssertEqual(stickerRotation(id: v.id), v.rotation, accuracy: 1e-12, "rotation of \(v.id)")
        }
    }

    func testRotationCustomRange() {
        // §8: c_ai with range 1.5 → −0.77.
        XCTAssertEqual(stickerRotation(id: "c_ai", range: 1.5), -0.77, accuracy: 1e-12)
    }

    func testRotationNonASCIIVectors() {
        // JS-computed, exercises the UTF-16 path end to end.
        XCTAssertEqual(stickerRotation(id: "café"), 1.91, accuracy: 1e-12)
        XCTAssertEqual(stickerRotation(id: "café🙂"), 2.52, accuracy: 1e-12)
        XCTAssertEqual(stickerRotation(id: "über-id"), 2.61, accuracy: 1e-12)
    }

    func testRotationDeterministicForSameId() {
        XCTAssertEqual(stickerRotation(id: "c_ai"), stickerRotation(id: "c_ai"))
    }

    func testRotationDiffersForDifferentIds() {
        XCTAssertNotEqual(stickerRotation(id: "c_ai"), stickerRotation(id: "c_tiktok"))
    }

    func testRotationStaysInsideSpecRange() {
        for id in ["c_ai", "c_tiktok", "c_x", "c_y", "c_z", "abc", "long-id-with-stuff"] {
            let r = stickerRotation(id: id)
            XCTAssertGreaterThanOrEqual(r, -4, "rotation of \(id)")
            XCTAssertLessThanOrEqual(r, 4, "rotation of \(id)")
        }
        let custom = stickerRotation(id: "c_ai", range: 1.5)
        XCTAssertGreaterThanOrEqual(custom, -1.5)
        XCTAssertLessThanOrEqual(custom, 1.5)
    }

    func testRotationHasTwoDecimalPrecision() {
        // Math.round(angle * 100) / 100 → value×100 is integral.
        for id in ["c_ai", "c_tiktok", "demo-cl-1", "demo-cl-2", "demo-cl-3"] {
            let scaled = stickerRotation(id: id) * 100
            XCTAssertEqual(scaled, scaled.rounded(), accuracy: 1e-9, "rotation of \(id) not 2-decimal")
        }
    }

    // MARK: - Measured sticker rows

    func testEmptyRoundHasNoLayout() {
        XCTAssertEqual(centeredStickerFrames([], width: 276), [])
    }

    func testSingleStickerIsCentered() {
        XCTAssertEqual(centeredStickerFrames([CGSize(width: 120, height: 80)], width: 300),
                       [CGRect(x: 90, y: 0, width: 120, height: 80)])
    }

    func testExactFitStaysInOneRow() {
        let sizes = [CGSize(width: 120, height: 80), CGSize(width: 90, height: 60)]
        XCTAssertEqual(centeredStickerFrames(sizes, width: 210),
                       [CGRect(x: 0, y: 0, width: 120, height: 80),
                        CGRect(x: 120, y: 10, width: 90, height: 60)])
    }

    func testNextRowStartsAfterTallestSticker() {
        let sizes = [CGSize(width: 120, height: 120), CGSize(width: 90, height: 60), CGSize(width: 80, height: 60)]
        let frames = centeredStickerFrames(sizes, width: 276)
        XCTAssertEqual(frames[2].minY, 120)
        XCTAssertEqual(frames[2].midX, 138)
    }

    func testLargestTextCanScrollVertically() {
        let long = CGSize(width: 276, height: 1360)
        let frames = centeredStickerFrames([long, long], width: 276)
        XCTAssertEqual(frames[1].maxY, 2720)
    }

    func testSampleRoundNeverCoversAnotherAnswer() {
        let sizes = [CGSize(width: 156, height: 120), CGSize(width: 198, height: 86),
                     CGSize(width: 138, height: 86), CGSize(width: 165, height: 86),
                     CGSize(width: 101, height: 72), CGSize(width: 100, height: 66)]
        for width: CGFloat in [276, 331, 349, 396] {
            let frames = centeredStickerFrames(sizes, width: width)
            XCTAssertEqual(frames.map(\.size), sizes)
            for (index, frame) in frames.enumerated() {
                XCTAssertGreaterThanOrEqual(frame.minX, 0)
                XCTAssertLessThanOrEqual(frame.maxX, width)
                XCTAssertFalse(frames.dropFirst(index + 1).contains { $0.intersects(frame) })
            }
        }
    }

    func testAllOneHundredAnswersHaveAReachableRow() {
        let size = CGSize(width: 100, height: 66)
        let frames = centeredStickerFrames(Array(repeating: size, count: 100), width: 276)
        XCTAssertEqual(frames.count, 100)
        XCTAssertEqual(frames.last?.maxY, 50 * 66)
    }

    func testTightProposalStillMakesProgress() {
        let size = CGSize(width: 44, height: 66)
        XCTAssertEqual(centeredStickerFrames([size, size], width: 0).last?.minY, 66)
    }

    @MainActor
    func testRevealUsesOnlyRealVoteCountsAndValidPercentages() {
        func answer(_ votes: Int, _ share: Double) -> YesterdayCluster {
            .init(id: "result", canonicalText: "toast", submissionCount: votes, finalRank: 1, finalPctOfTotal: share)
        }
        XCTAssertEqual(RevealView.resultLabel(answer(1, 0)), "1 vote")
        XCTAssertEqual(RevealView.resultLabel(answer(2, 1.1)), "2 votes")
        XCTAssertEqual(RevealView.resultLabel(answer(1, 0.0001)), "1 vote")
        let final = 0.24.formatted(.percent) + " of votes at close"
        XCTAssertEqual(RevealView.resultLabel(answer(24, 0.24)), final)
        // Withdrawals change the count, not the percentage frozen at close.
        XCTAssertEqual(RevealView.resultLabel(answer(1, 0.24)), final)
    }

    @MainActor
    func testMatchedVotesExcludeMyOwnVote() {
        XCTAssertEqual(WordcloudView.matchLabel(votes: 2), "1 other vote matches yours")
        XCTAssertEqual(WordcloudView.matchLabel(votes: 32), "31 other votes match yours")
    }
}
