import XCTest
@testable import Cinch

final class BurnInSubtitleStyleTests: XCTestCase {
    private func video(_ w: Int, _ h: Int, transfer: String? = "smpte2084", bitDepth: Int = 10) -> VideoStream {
        VideoStream(codec: "hevc", width: w, height: h, frameRate: 24, bitDepth: bitDepth,
                    pixelFormat: "yuv420p10le", colorPrimaries: "bt2020", colorTransfer: transfer,
                    colorSpace: "bt2020nc", hdr10Metadata: nil)
    }

    /// Rendered pixel height = script size × frame height / 288.
    private func pixels(_ w: Int, _ h: Int) -> Double {
        BurnInSubtitleStyle.fontSize(width: w, height: h) * Double(h) / 288
    }

    func testSixteenByNineIsFivePercentOfHeight() {
        XCTAssertEqual(pixels(3840, 2160), 108, accuracy: 0.01)
        XCTAssertEqual(pixels(1920, 1080), 54, accuracy: 0.01)
        // Same script size at every 16:9 resolution, so it survives the downscale.
        XCTAssertEqual(BurnInSubtitleStyle.fontSize(width: 3840, height: 2160),
                       BurnInSubtitleStyle.fontSize(width: 1920, height: 1080), accuracy: 0.001)
    }

    func testScopeFilmKeepsSixteenByNineTextSize() {
        XCTAssertEqual(pixels(3840, 1606), 108, accuracy: 0.01)
    }

    func testFourByThreeUsesItsOwnHeight() {
        XCTAssertEqual(pixels(1440, 1080), 54, accuracy: 0.01)
    }

    func testPortraitIsCappedByWidth() {
        XCTAssertEqual(pixels(1080, 1920), 54, accuracy: 0.01)
    }

    func testHDRWhiteIsReferenceWhiteNotPeak() {
        XCTAssertTrue(BurnInSubtitleStyle.forceStyle(for: video(3840, 2160)).contains("PrimaryColour=&H00949494"))
        XCTAssertTrue(BurnInSubtitleStyle.forceStyle(for: video(3840, 2160, transfer: "arib-std-b67"))
            .contains("PrimaryColour=&H00BFBFBF"))
        XCTAssertTrue(BurnInSubtitleStyle.forceStyle(for: video(1920, 1080, transfer: "bt709", bitDepth: 8))
            .contains("PrimaryColour=&H00FFFFFF"))
        XCTAssertTrue(BurnInSubtitleStyle.forceStyle(for: video(1920, 1080, transfer: nil, bitDepth: 8))
            .contains("PrimaryColour=&H00FFFFFF"))
    }

    func testStyleIsHeitiWithBlackOutline() {
        let style = BurnInSubtitleStyle.forceStyle(for: video(3840, 2160))
        XCTAssertTrue(style.contains("FontName=Heiti SC"))
        XCTAssertTrue(style.contains("OutlineColour=&H00000000"))
        XCTAssertTrue(style.contains("BorderStyle=1"))
        XCTAssertTrue(style.contains("FontSize=14.40"))
        XCTAssertTrue(style.contains("Outline=1.08"))
    }

    func testASSFilesKeepTheirOwnStyles() {
        XCTAssertTrue(BurnInSubtitleStyle.appliesTo(URL(fileURLWithPath: "/a/b.srt")))
        XCTAssertTrue(BurnInSubtitleStyle.appliesTo(URL(fileURLWithPath: "/a/b.vtt")))
        XCTAssertFalse(BurnInSubtitleStyle.appliesTo(URL(fileURLWithPath: "/a/b.ASS")))
        XCTAssertFalse(BurnInSubtitleStyle.appliesTo(URL(fileURLWithPath: "/a/b.ssa")))
    }
}
