import XCTest
@testable import Cinch

final class X265ZonesTests: XCTestCase {
    private func curve(segmentCount: Int, durationEach: TimeInterval) -> BitrateCurve {
        let avgBitrate = 5_000_000
        let segments = (0..<segmentCount).map { i in
            BitrateSegment(
                start: Double(i) * durationEach,
                end: Double(i + 1) * durationEach,
                bitrate: avgBitrate + (i % 5 - 2) * 100_000
            )
        }
        return BitrateCurve(
            avgBitrate: avgBitrate,
            segments: segments,
            vbvMaxrate: 9_000_000, vbvBufsize: 18_000_000
        )
    }

    func testFewSegmentsPassThroughUnmerged() {
        let c = curve(segmentCount: 5, durationEach: 60)
        let zones = X265Options.bitrateZones(curve: c, frameRate: 24)!
        XCTAssertEqual(zones.split(separator: "/").count, 5)
    }

    func testThousandsOfSegmentsCollapseToAtMostMaxZones() {
        let c = curve(segmentCount: 11_000, durationEach: 1)
        let zones = X265Options.bitrateZones(curve: c, frameRate: 24)!
        let count = zones.split(separator: "/").count
        XCTAssertLessThanOrEqual(count, X265Options.maxZones)
        // Still non-trivial coverage – not a single bucket.
        XCTAssertGreaterThan(count, X265Options.maxZones / 2)
    }

    func testMergedZoneLengthStaysWellUnderArgMax() {
        let c = curve(segmentCount: 11_000, durationEach: 1)
        let zones = X265Options.bitrateZones(curve: c, frameRate: 24)!
        // 128 zones at ~25 bytes each is well under macOS ARG_MAX ≈ 256 KB.
        XCTAssertLessThan(zones.count, 16_000)
    }

    func testFrameBoundariesAreNonOverlappingWhenMerged() {
        let c = curve(segmentCount: 1_000, durationEach: 1)
        let zones = X265Options.bitrateZones(curve: c, frameRate: 24)!
        var previousEnd = -1
        for entry in zones.split(separator: "/") {
            let parts = entry.split(separator: ",")
            let first = Int(parts[0])!
            let endInclusive = Int(parts[1])!
            XCTAssertGreaterThan(first, previousEnd, "zones overlap: \(entry)")
            previousEnd = endInclusive
        }
    }

    func testSingleSegmentReturnsNilBecauseNothingToWeight() {
        let c = curve(segmentCount: 1, durationEach: 60)
        XCTAssertNil(X265Options.bitrateZones(curve: c, frameRate: 24))
    }
}
