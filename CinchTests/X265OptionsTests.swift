import XCTest
@testable import Cinch

final class X265OptionsTests: XCTestCase {
    private let statsFile = URL(fileURLWithPath: "/tmp/cinch.stats")
    private let outputFile = URL(fileURLWithPath: "/tmp/cinch.hevc")
    private let inputFile = URL(fileURLWithPath: "/tmp/in.mkv")

    private var sampleCurve: BitrateCurve {
        BitrateCurve(
            avgBitrate: 5_000_000,
            segments: [BitrateSegment(start: 0, end: 60, bitrate: 5_000_000)],
            vbvMaxrate: 9_000_000,
            vbvBufsize: 18_000_000
        )
    }

    private var sampleHDR10: HDR10Metadata {
        HDR10Metadata(
            displayPrimariesRed:   (34000, 16000),
            displayPrimariesGreen: (13250, 34500),
            displayPrimariesBlue:  (7500, 3000),
            whitePoint:            (15635, 16450),
            maxLuminance:          10_000_000,
            minLuminance:          50,
            maxCLL:                1000, maxFALL: 400
        )
    }

    func testParamsIncludePassAndBitrateInKbps() {
        let params = X265Options.params(
            pass: 1, statsFile: statsFile, curve: sampleCurve, hdr10: nil
        )
        XCTAssertTrue(params.contains("pass=1"))
        XCTAssertTrue(params.contains("stats=\(statsFile.path)"))
        XCTAssertTrue(params.contains("bitrate=5000"))
        XCTAssertTrue(params.contains("vbv-maxrate=9000"))
        XCTAssertTrue(params.contains("vbv-bufsize=18000"))
    }

    func testParamsIncludeHDR10Block() {
        let params = X265Options.params(
            pass: 2, statsFile: statsFile, curve: sampleCurve, hdr10: sampleHDR10
        )
        XCTAssertTrue(params.contains("hdr10=1"))
        XCTAssertTrue(params.contains("hdr10-opt=1"))
        XCTAssertTrue(params.contains("repeat-headers=1"))
        XCTAssertTrue(params.contains("master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,50)"))
        XCTAssertTrue(params.contains("max-cll=1000,400"))
        XCTAssertTrue(params.contains("colorprim=bt2020"))
        XCTAssertTrue(params.contains("transfer=smpte2084"))
        XCTAssertTrue(params.contains("colormatrix=bt2020nc"))
    }

    func testPass1DiscardsOutput() {
        let args = X265Options.ffmpegArguments(
            inputURL: inputFile,
            pass: 1, statsFile: statsFile, outputURL: nil, preset: .slow,
            x265Params: "pass=1"
        )
        XCTAssertTrue(args.contains("/dev/null"))
        XCTAssertFalse(args.contains(outputFile.path))
        XCTAssertTrue(args.contains("libx265"))
        XCTAssertTrue(args.contains("yuv420p10le"))
    }

    func testPass2WritesOutput() {
        let args = X265Options.ffmpegArguments(
            inputURL: inputFile,
            pass: 2, statsFile: statsFile, outputURL: outputFile, preset: .slow,
            x265Params: "pass=2"
        )
        XCTAssertTrue(args.contains(outputFile.path))
        XCTAssertTrue(args.contains("hevc"))
    }

    func testPassesIncludeAudioAndSubtitleDrop() {
        let args = X265Options.ffmpegArguments(
            inputURL: inputFile,
            pass: 2, statsFile: statsFile, outputURL: outputFile, preset: .slower,
            x265Params: "pass=2"
        )
        XCTAssertTrue(args.contains("-an"))
        XCTAssertTrue(args.contains("-sn"))
        XCTAssertTrue(args.contains("slower"))
    }
}
