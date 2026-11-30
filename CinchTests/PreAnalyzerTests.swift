import XCTest
@testable import Cinch

final class PreAnalyzerTests: XCTestCase {
    func testParsesSignalstatsMetadataLog() {
        let log = """
        frame:0    pts:0        pts_time:0
        lavfi.signalstats.YDIF=12.5
        lavfi.scene_score=0.00
        frame:1    pts:24000    pts_time:1.000
        lavfi.signalstats.YDIF=24.0
        lavfi.scene_score=0.35
        frame:2    pts:48000    pts_time:2.000
        lavfi.signalstats.YDIF=6.0
        lavfi.scene_score=0.00
        """
        let curve = PreAnalyzer.parseMetadataLog(log, duration: 3)
        XCTAssertEqual(curve.samples.count, 3)
        XCTAssertEqual(curve.samples[0].timestamp, 0, accuracy: 0.001)
        XCTAssertEqual(curve.samples[1].timestamp, 1.0, accuracy: 0.001)
        XCTAssertEqual(curve.samples[2].timestamp, 2.0, accuracy: 0.001)
        XCTAssertEqual(curve.sceneChanges, [1.0])
        XCTAssertGreaterThan(curve.avgComplexity, 0)
        XCTAssertLessThanOrEqual(curve.peakComplexity, 1.0)
    }

    func testStaticTextureGetsMoreWeightWithoutMotion() {
        let log = """
        frame:0 pts_time:0
        lavfi.signalstats.YDIF=0
        lavfi.entropy.normalized_entropy.normal.Y=0.10
        frame:1 pts_time:1
        lavfi.signalstats.YDIF=0
        lavfi.entropy.normalized_entropy.normal.Y=0.75
        """
        let curve = PreAnalyzer.parseMetadataLog(log, duration: 2)
        XCTAssertEqual(curve.samples.count, 2)
        XCTAssertGreaterThan(curve.samples[1].complexity, curve.samples[0].complexity)
    }

    func testEmptyLogReturnsEmptyCurve() {
        let curve = PreAnalyzer.parseMetadataLog("", duration: 10)
        XCTAssertTrue(curve.samples.isEmpty)
        XCTAssertEqual(curve.avgComplexity, 0)
    }

    func testHandlesHighMotionClampedTo1() {
        let log = """
        frame:0    pts_time:0
        lavfi.signalstats.YDIF=500.0
        lavfi.scene_score=1.0
        """
        let curve = PreAnalyzer.parseMetadataLog(log, duration: 1)
        XCTAssertEqual(curve.samples.first?.complexity ?? -1, 1.0, accuracy: 0.001)
    }
}
