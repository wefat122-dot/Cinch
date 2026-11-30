import XCTest
@testable import Cinch

final class ProbeTests: XCTestCase {
    private func loadFixture(_ name: String, file: StaticString = #filePath) throws -> Data {
        let testFile = URL(fileURLWithPath: "\(file)")
        let fixtureURL = testFile
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("\(name).json")
        return try Data(contentsOf: fixtureURL)
    }

    func testParsesHDR10SampleMetadata() throws {
        let data = try loadFixture("hdr10_sample")
        let metadata = try Probe.parse(data: data)

        XCTAssertEqual(metadata.duration, 7200, accuracy: 0.1)
        XCTAssertEqual(metadata.fileSize, 20_000_000_000)
        XCTAssertEqual(metadata.container, "matroska,webm")

        XCTAssertEqual(metadata.video.codec, "hevc")
        XCTAssertEqual(metadata.video.width, 3840)
        XCTAssertEqual(metadata.video.height, 2160)
        XCTAssertEqual(metadata.video.bitDepth, 10)
        XCTAssertEqual(metadata.video.colorTransfer, "smpte2084")
        XCTAssertEqual(metadata.video.colorPrimaries, "bt2020")

        let hdr = try XCTUnwrap(metadata.video.hdr10Metadata)
        XCTAssertEqual(hdr.displayPrimariesRed.x, 34000)
        XCTAssertEqual(hdr.displayPrimariesGreen.x, 13250)
        XCTAssertEqual(hdr.displayPrimariesBlue.y, 3000)
        XCTAssertEqual(hdr.whitePoint.x, 15635)
        XCTAssertEqual(hdr.maxLuminance, 10_000_000)
        XCTAssertEqual(hdr.minLuminance, 50)
        XCTAssertEqual(hdr.maxCLL, 1000)
        XCTAssertEqual(hdr.maxFALL, 400)

        let expected = "G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,50)"
        XCTAssertEqual(hdr.masterDisplayString, expected)
        XCTAssertEqual(hdr.maxCllString, "1000,400")
    }

    func testHDR10DetectionClassifiesHDR10() throws {
        let data = try loadFixture("hdr10_sample")
        let metadata = try Probe.parse(data: data)
        let profile = HDRDetector.detect(metadata.video)
        XCTAssertTrue(profile.isHDR)
        if case .hdr10(let md) = profile {
            XCTAssertNotNil(md)
        } else {
            XCTFail("Expected HDR10, got \(profile)")
        }
    }

    func testAudioTracksAndCommentaryDetection() throws {
        let data = try loadFixture("hdr10_sample")
        let metadata = try Probe.parse(data: data)

        XCTAssertEqual(metadata.audioTracks.count, 2)
        let primary = metadata.audioTracks[0]
        XCTAssertEqual(primary.codec, "truehd")
        XCTAssertEqual(primary.channels, 8)
        XCTAssertTrue(primary.isDefault)
        XCTAssertTrue(primary.isAtmos)
        XCTAssertFalse(primary.isCommentary)

        let commentary = metadata.audioTracks[1]
        XCTAssertTrue(commentary.isCommentary)
    }

    func testSubtitleGraphicalClassification() throws {
        let data = try loadFixture("hdr10_sample")
        let metadata = try Probe.parse(data: data)

        XCTAssertEqual(metadata.subtitleTracks.count, 2)
        XCTAssertFalse(metadata.subtitleTracks[0].isGraphical)
        XCTAssertTrue(metadata.subtitleTracks[1].isGraphical)
        XCTAssertTrue(metadata.subtitleTracks[0].isDefault)
    }

    func testFrameRateParses2398() {
        XCTAssertEqual(Probe.parseFrameRate("24000/1001"), 23.976, accuracy: 0.001)
        XCTAssertEqual(Probe.parseFrameRate("30/1"), 30.0, accuracy: 0.001)
        XCTAssertEqual(Probe.parseFrameRate("25"), 25.0, accuracy: 0.001)
        XCTAssertEqual(Probe.parseFrameRate(nil), 0)
    }
}
