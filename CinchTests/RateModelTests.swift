import XCTest
@testable import Cinch

final class RateModelTests: XCTestCase {
    func testFitRecoversExactModel() {
        // bytes/s = exp(10 + 0.15·level) · (c/0.5); levels 60/62, complexities 0.3/0.7
        let obs = [(60, 0.3), (62, 0.3), (60, 0.7), (62, 0.7)].map { l, c in
            ProbeObservation(level: l, seconds: 4,
                             bytes: Int64((4 * exp(10 + 0.15 * Double(l)) * c / 0.5).rounded()), complexity: c)
        }
        let m = RateModel.fit(obs)!
        XCTAssertEqual(m.slope, 0.15, accuracy: 1e-6)
        XCTAssertEqual(m.bytesPerSecond(level: 64, complexity: 0.5), exp(10 + 0.15 * 64), accuracy: exp(10 + 0.15 * 64) * 1e-6)
    }

    func testSingleLevelUsesDefaultSlope() {
        let m = RateModel.fit([ProbeObservation(level: 60, seconds: 2, bytes: 1_000_000, complexity: 0.5)])!
        XCTAssertEqual(m.slope, RateModel.defaultSlope, accuracy: 1e-12)
        XCTAssertEqual(m.bytesPerSecond(level: 60, complexity: 0.5), 500_000, accuracy: 1)
    }

    func testSlopeClamped() {
        let steep = RateModel.fit([
            ProbeObservation(level: 60, seconds: 4, bytes: 1_000_000, complexity: 0.5),
            ProbeObservation(level: 62, seconds: 4, bytes: 100_000_000, complexity: 0.5),
        ])!
        XCTAssertEqual(steep.slope, RateModel.slopeRange.upperBound, accuracy: 1e-12)
        let flat = RateModel.fit([
            ProbeObservation(level: 60, seconds: 4, bytes: 1_000_000, complexity: 0.5),
            ProbeObservation(level: 62, seconds: 4, bytes: 1_000_000, complexity: 0.5),
        ])!
        XCTAssertEqual(flat.slope, RateModel.slopeRange.lowerBound, accuracy: 1e-12)
    }

    func testNonPositiveComplexityTreatedAsReference() {
        let m = RateModel.fit([
            ProbeObservation(level: 60, seconds: 2, bytes: 1_000_000, complexity: 0),
            ProbeObservation(level: 60, seconds: 2, bytes: 1_000_000, complexity: 0),
        ])!
        XCTAssertEqual(m.referenceComplexity, 1)
        XCTAssertEqual(m.bytesPerSecond(level: 60, complexity: 0), 500_000, accuracy: 1)
    }

    func testEmptyIsNil() { XCTAssertNil(RateModel.fit([])) }
}
