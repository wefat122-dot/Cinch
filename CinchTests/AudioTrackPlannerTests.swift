import XCTest
@testable import Cinch

final class AudioTrackPlannerTests: XCTestCase {
    private func track(
        codec: String,
        bitrate: Int? = nil,
        isAtmos: Bool = false,
        isCommentary: Bool = false,
        title: String? = nil
    ) -> AudioTrack {
        AudioTrack(
            index: 0, codec: codec, channels: 6, channelLayout: "5.1",
            sampleRate: 48000, bitrate: bitrate, language: "eng",
            title: title, isDefault: true,
            isCommentary: isCommentary, isAtmos: isAtmos
        )
    }

    func testTrueHDDownmixesToDolbyStereo() {
        let action = AudioTrackPlanner.defaultAction(for: track(codec: "truehd"))
        XCTAssertEqual(action, .downmixDolbyStereo)
    }

    func testEAC3AtmosDownmixesButPlainEAC3Passes() {
        XCTAssertEqual(AudioTrackPlanner.defaultAction(for: track(codec: "eac3", isAtmos: true)),
                       .downmixDolbyStereo)
        XCTAssertEqual(AudioTrackPlanner.defaultAction(for: track(codec: "eac3", isAtmos: false)),
                       .passthrough)
    }

    func testDTSHDMADownmixes() {
        let hd = track(codec: "dts", bitrate: 1_500_000)
        let std = track(codec: "dts", bitrate: 768_000)
        XCTAssertEqual(AudioTrackPlanner.defaultAction(for: hd), .downmixDolbyStereo)
        XCTAssertEqual(AudioTrackPlanner.defaultAction(for: std), .passthrough)
    }

    func testCodecsThatJustPassthrough() {
        for codec in ["ac3", "aac", "opus", "flac"] {
            XCTAssertEqual(AudioTrackPlanner.defaultAction(for: track(codec: codec)),
                           .passthrough, "codec \(codec) should passthrough")
        }
    }

    func testUnknownCodecTranscodesToAAC() {
        let action = AudioTrackPlanner.defaultAction(for: track(codec: "weirdcodec"))
        XCTAssertEqual(action, .transcodeAAC(bitrate: 256))
    }

    func testCommentaryIsKeptButUnticked() {
        let main = track(codec: "ac3")
        let commentary = track(codec: "ac3", isCommentary: true, title: "Director Commentary")
        let plans = AudioTrackPlanner.plan([main, commentary])
        XCTAssertEqual(plans.count, 2)
        XCTAssertTrue(plans[0].include)
        XCTAssertFalse(plans[1].include)
        XCTAssertEqual(plans[1].action, .passthrough)
    }
}
