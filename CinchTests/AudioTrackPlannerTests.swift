import XCTest
@testable import Cinch

final class AudioTrackPlannerTests: XCTestCase {
    private func track(
        codec: String,
        bitrate: Int? = nil,
        isAtmos: Bool = false,
        isCommentary: Bool = false,
        title: String? = nil,
        channels: Int = 6,
        profile: String? = nil
    ) -> AudioTrack {
        AudioTrack(
            index: 0, codec: codec, channels: channels, channelLayout: channels >= 6 ? "5.1" : "stereo",
            sampleRate: 48000, bitrate: bitrate, language: "eng",
            title: title, isDefault: true,
            isCommentary: isCommentary, isAtmos: isAtmos, profile: profile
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

    func testLosslessDTSDownmixesToStereo() {
        XCTAssertEqual(AudioTrackPlanner.defaultAction(for: track(codec: "dts", profile: "DTS-HD MA")),
                       .downmixDolbyStereo)
        XCTAssertEqual(AudioTrackPlanner.defaultAction(for: track(codec: "dts", profile: "DTS-HD MA + DTS:X")),
                       .downmixDolbyStereo)
        // MKV often has no profile, but a lossless track is easily > 1.6 Mbps.
        XCTAssertEqual(AudioTrackPlanner.defaultAction(for: track(codec: "dts", bitrate: 3_500_000)),
                       .downmixDolbyStereo)
    }

    func testLossyDTSBecomesAC3InsteadOfSilentPassthrough() {
        XCTAssertEqual(AudioTrackPlanner.defaultAction(for: track(codec: "dts", bitrate: 1_509_000, profile: "DTS")),
                       .downmixDolby51)
        XCTAssertEqual(AudioTrackPlanner.defaultAction(for: track(codec: "dts", channels: 2, profile: "DTS Express")),
                       .transcodeAAC(bitrate: 256))
    }

    func testCodecsThatJustPassthrough() {
        for codec in ["ac3", "eac3", "aac", "flac", "alac", "mp3"] {
            XCTAssertEqual(AudioTrackPlanner.defaultAction(for: track(codec: codec)),
                           .passthrough, "codec \(codec) should passthrough")
        }
    }

    func testCodecsAppleCantPlayAreTranscoded() {
        for codec in ["opus", "vorbis", "pcm_s24le"] {
            XCTAssertEqual(AudioTrackPlanner.defaultAction(for: track(codec: codec)),
                           .transcodeAAC(bitrate: 256), "codec \(codec)")
        }
    }

    func testManualPassthroughOfUnsupportedCodecIsOverridden() {
        let truehd = AudioTrackPlan(source: track(codec: "truehd", channels: 8), include: true, action: .passthrough)
        XCTAssertEqual(AudioTrackPlanner.effectiveAction(for: truehd), .downmixDolby51)
        let stereoDTS = AudioTrackPlan(source: track(codec: "dts", channels: 2), include: true, action: .passthrough)
        XCTAssertEqual(AudioTrackPlanner.effectiveAction(for: stereoDTS), .transcodeAAC(bitrate: 256))
        let ac3 = AudioTrackPlan(source: track(codec: "ac3"), include: true, action: .passthrough)
        XCTAssertEqual(AudioTrackPlanner.effectiveAction(for: ac3), .passthrough)
    }

    func testSurroundOfStereoSourceFallsBackToAAC() {
        let plan = AudioTrackPlan(source: track(codec: "aac", channels: 2), include: true, action: .downmixDolby51)
        XCTAssertEqual(AudioTrackPlanner.effectiveAction(for: plan), .transcodeAAC(bitrate: 256))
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
