import XCTest
@testable import Cinch

final class RatePlannerTests: XCTestCase {
    let model = RateModel(intercept: 0, slope: 0.15, referenceComplexity: 1)

    func pred(_ l: Int, _ s: Double = 10, _ c: Double = 1) -> Double { s * exp(0.15 * Double(l)) * c }

    func testExactBudgetGivesUniformLevel() {
        let chunks = Array(repeating: ChunkPlanInput(seconds: 10, complexity: 1), count: 4)
        XCTAssertEqual(RatePlanner.plan(chunks: chunks, budget: Int64(4 * pred(60)) + 1, model: model),
                       .levels([60, 60, 60, 60]))
    }

    func testCheapestChunksUpgradedFirst() {
        let chunks = [1.0, 0.5, 1.0, 0.5].map { ChunkPlanInput(seconds: 10, complexity: $0) }
        let base = [1.0, 0.5, 1.0, 0.5].reduce(0) { $0 + pred(60, 10, $1) }
        let upgradeHalf = pred(62, 10, 0.5) - pred(60, 10, 0.5)
        let budget = Int64(base + 2 * upgradeHalf) + 1
        XCTAssertEqual(RatePlanner.plan(chunks: chunks, budget: budget, model: model), .levels([60, 62, 60, 62]))
    }

    func testInfeasibleReportsMinimum() {
        let chunks = [ChunkPlanInput(seconds: 10, complexity: 1)]
        XCTAssertEqual(RatePlanner.plan(chunks: chunks, budget: 10, model: model),
                       .infeasible(minimumBytes: Int64(pred(46).rounded(.up))))
    }

    func testHugeBudgetStopsAtMax() {
        XCTAssertEqual(RatePlanner.plan(chunks: [ChunkPlanInput(seconds: 10, complexity: 1)],
                                        budget: .max / 2, model: model), .levels([RatePlanner.maxLevel]))
    }

    func testSourceBitrateCap() {
        let cap = exp(0.15 * 64) + 1   // level 64 fits, 66 doesn't
        XCTAssertEqual(RatePlanner.plan(chunks: [ChunkPlanInput(seconds: 10, complexity: 1)],
                                        budget: .max / 2, model: model, maxBytesPerSecond: cap), .levels([64]))
    }

    func testCorrectionLowersLevels() {
        let chunks = Array(repeating: ChunkPlanInput(seconds: 10, complexity: 1), count: 2)
        let budget = Int64(2 * pred(60))
        guard case .levels(let levels) = RatePlanner.plan(chunks: chunks, budget: budget, model: model,
                                                           correction: 1.5) else {
            return XCTFail("expected levels")
        }
        XCTAssertEqual(levels.count, 2)
        XCTAssertTrue(levels.allSatisfy { $0 < 60 }, "\(levels)")
        let total = levels.reduce(0.0) { $0 + pred($1) } * 1.5
        XCTAssertLessThanOrEqual(total, Double(budget))
    }

    func testPreviousLevelLimitsJump() {
        XCTAssertEqual(RatePlanner.plan(chunks: [ChunkPlanInput(seconds: 10, complexity: 1)],
                                        budget: .max / 2, model: model, previousLevel: 60), .levels([62]))
    }

    func testTailCorrectionWalksBack() {
        let saving = 1 - exp(-0.3)                       // one step at slope 0.15
        let r = RatePlanner.tailCorrection(levels: [60, 60, 46, 60], actualBytes: [100, 100, 100, 100],
                                           excess: Int64((100 * saving * 1.5 / 1.2).rounded(.down)), model: model)
        XCTAssertEqual(r, [3: 58, 1: 58])               // skips index 2 (already at 46)
    }

    func testInitialProbeLevel() {
        XCTAssertEqual(RatePlanner.initialProbeLevel(bitsPerPixel: 0.015), 60)
        XCTAssertEqual(RatePlanner.initialProbeLevel(bitsPerPixel: 0.015 * 1.96), 64)
        XCTAssertEqual(RatePlanner.initialProbeLevel(bitsPerPixel: 0.0001), 50)
        XCTAssertEqual(RatePlanner.initialProbeLevel(bitsPerPixel: 10), 68)
    }
}
