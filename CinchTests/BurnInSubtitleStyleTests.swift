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

    private func assFile(_ scriptInfo: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cinch-tests-\(UUID().uuidString).ass")
        try "[Script Info]\nScriptType: v4.00+\n\(scriptInfo)\n\n[V4+ Styles]\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testASSScriptHeightFollowsLibassRules() throws {
        let cases: [(String, Double)] = [
            ("PlayResX: 1920\nPlayResY: 1080", 1080),
            ("playresy:720", 720),
            ("PlayResX: 1280", 1024),
            ("PlayResX: 1920", 1440),
            ("", 288),
        ]
        for (info, expected) in cases {
            let url = try assFile(info)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertEqual(BurnInSubtitleStyle.scriptHeight(ofASS: url), expected, info)
        }
    }

    func testASSDefaultStyleSizesAgainstItsOwnCanvas() {
        // 108 px on a 2160-line frame = 54 units on a 1080-unit canvas.
        XCTAssertEqual(BurnInSubtitleStyle.fontSize(width: 3840, height: 2160, scriptHeight: 1080), 54, accuracy: 0.01)
        let style = BurnInSubtitleStyle.forceStyle(for: video(3840, 2160), scriptHeight: 1080)
        XCTAssertTrue(style.contains("FontSize=54.00"))
        XCTAssertTrue(style.contains("ScaledBorderAndShadow=yes"))
        XCTAssertFalse(style.contains("ScaleX"))
    }

    func testASSFilesKeepTheirOwnStyles() {
        XCTAssertTrue(BurnInSubtitleStyle.appliesTo(URL(fileURLWithPath: "/a/b.srt")))
        XCTAssertTrue(BurnInSubtitleStyle.appliesTo(URL(fileURLWithPath: "/a/b.vtt")))
        XCTAssertFalse(BurnInSubtitleStyle.appliesTo(URL(fileURLWithPath: "/a/b.ASS")))
        XCTAssertFalse(BurnInSubtitleStyle.appliesTo(URL(fileURLWithPath: "/a/b.ssa")))
        XCTAssertTrue(BurnInSubtitleStyle.appliesTo(URL(fileURLWithPath: "/a/b.ass"), assUsesDefaultStyle: true))
    }
}
