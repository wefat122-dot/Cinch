import XCTest
@testable import Cinch

final class FFmpegProgressParserTests: XCTestCase {
    func testParsesTimeFromFrameLine() {
        let line = "frame=  142 fps= 25 q=28.0 size=     256kB time=00:00:05.89 bitrate= 356.3kbits/s speed=1.03x"
        XCTAssertEqual(FFmpegProgressParser.parseTime(in: line)!, 5.89, accuracy: 0.001)
    }

    func testCaptureSkipsRightAlignedPaddingAroundFps() {
        // ffmpeg right-aligns numeric fields, so "fps=" is often followed by spaces.
        XCTAssertEqual(FFmpegProgressParser.capture(after: "fps=", in: "frame=  142 fps= 25 q=28.0"), "25")
        XCTAssertEqual(FFmpegProgressParser.capture(after: "fps=", in: "fps=  1024"), "1024")
        XCTAssertEqual(FFmpegProgressParser.capture(after: "fps=", in: "fps=25"), "25")
    }

    func testFpsOfZeroIsIgnoredSoWeKeepThePreviousReading() {
        let parser = FFmpegProgressParser(totalDuration: 100)
        parser.append(Data("frame=  0 fps=0.0 q=0.0 time=00:00:00.00\n".utf8))
        XCTAssertNil(parser.fps)                          // initial 0.0 ignored
        parser.append(Data("frame= 50 fps= 24 q=28.0 time=00:00:02.00\n".utf8))
        XCTAssertEqual(parser.fps, 24.0)                  // real reading set despite padding space
        parser.append(Data("frame= 99 fps= 25 q=28.0 time=00:00:04.00\n".utf8))
        XCTAssertEqual(parser.fps, 25.0)                  // keeps updating
    }

    func testSecondsIsNilUntilTheFirstTimeLine() {
        let parser = FFmpegProgressParser(totalDuration: 100)
        XCTAssertNil(parser.seconds)
        parser.append(Data("frame= 50 fps= 24 q=28.0 time=00:01:02.50\n".utf8))
        XCTAssertEqual(try XCTUnwrap(parser.seconds), 62.5, accuracy: 0.001)
    }

    func testParsesHMS() {
        XCTAssertEqual(FFmpegProgressParser.parseHMS("01:23:45.5")!, 5025.5, accuracy: 0.001)
        XCTAssertEqual(FFmpegProgressParser.parseHMS("00:00:00.0")!, 0)
    }

    func testIgnoresNA() {
        XCTAssertNil(FFmpegProgressParser.parseHMS("N/A"))
    }

    func testFractionAdvancesWithProgressChunks() {
        let parser = FFmpegProgressParser(totalDuration: 100)
        parser.append(Data("frame= 10 time=00:00:10.00 bitrate=1\n".utf8))
        XCTAssertEqual(parser.fractionComplete, 0.1, accuracy: 0.001)

        parser.append(Data("frame= 50 time=00:00:50.00\r".utf8))
        XCTAssertEqual(parser.fractionComplete, 0.5, accuracy: 0.001)

        parser.append(Data("frame= 999 time=00:02:30.00\n".utf8))
        XCTAssertEqual(parser.fractionComplete, 1.0, accuracy: 0.001)   // clamped
    }

    func testHandlesSplitChunk() {
        let parser = FFmpegProgressParser(totalDuration: 60)
        parser.append(Data("frame= 10 time=00:00:1".utf8))
        parser.append(Data("5.00 bitrate=1\n".utf8))
        XCTAssertEqual(parser.fractionComplete, 15.0 / 60, accuracy: 0.001)
    }
}
