import XCTest
@testable import Cinch

final class SegmentLookupTests: XCTestCase {
    private let segments = [
        BitrateSegment(start: 0,  end: 10, bitrate: 1_000_000),
        BitrateSegment(start: 10, end: 20, bitrate: 2_000_000),
        BitrateSegment(start: 20, end: 30, bitrate: 3_000_000),
    ]

    func testInitialSegmentIsFirst() {
        let lookup = SegmentLookup(segments: segments)
        XCTAssertEqual(lookup.current?.bitrate, 1_000_000)
    }

    func testAdvanceSkipsToCorrectSegment() {
        var lookup = SegmentLookup(segments: segments)
        XCTAssertNil(lookup.advance(to: 5))
        XCTAssertEqual(lookup.current?.bitrate, 1_000_000)
        XCTAssertEqual(lookup.advance(to: 12)?.bitrate, 2_000_000)
        XCTAssertEqual(lookup.advance(to: 25)?.bitrate, 3_000_000)
    }

    func testAdvancePastEndStaysOnLast() {
        var lookup = SegmentLookup(segments: segments)
        _ = lookup.advance(to: 1000)
        XCTAssertEqual(lookup.current?.bitrate, 3_000_000)
    }

    func testAdvanceCrossingMultipleAtOnce() {
        var lookup = SegmentLookup(segments: segments)
        XCTAssertEqual(lookup.advance(to: 21)?.bitrate, 3_000_000)
    }

    func testEmptySegments() {
        var lookup = SegmentLookup(segments: [])
        XCTAssertNil(lookup.current)
        XCTAssertNil(lookup.advance(to: 1))
    }
}
