import XCTest
@testable import Cinch

final class MP4MuxerTests: XCTestCase {
    private let video = URL(fileURLWithPath: "/tmp/cinch.hevc")
    private let source = URL(fileURLWithPath: "/tmp/in.mkv")
    private let output = URL(fileURLWithPath: "/tmp/out.mp4")

    private func audioTrack(codec: String, index: Int, lang: String? = "eng") -> AudioTrack {
        AudioTrack(
            index: index, codec: codec, channels: 2, channelLayout: "stereo",
            sampleRate: 48000, bitrate: nil, language: lang,
            title: nil, isDefault: index == 0,
            isCommentary: false, isAtmos: false
        )
    }

    private func subTrack(codec: String, index: Int, lang: String?) -> SubtitleTrack {
        SubtitleTrack(index: index, codec: codec, language: lang,
                      title: nil, isDefault: index == 0, isForced: false,
                      isGraphical: codec == "hdmv_pgs_subtitle")
    }

    func testArgsIncludeFaststart() {
        let args = MP4Muxer.buildArguments(
            videoURL: video, frameRate: 24,
            sourceURL: source, outputURL: output,
            audioPlan: [], subtitlePlan: .defaultPlan,
            subtitleTracks: []
        )
        XCTAssertTrue(args.contains("+faststart"))
        XCTAssertTrue(args.contains(output.path))
    }

    func testVideoIsTaggedHvc1ForAppleDevices() {
        let args = MP4Muxer.buildArguments(
            videoURL: video, frameRate: 24,
            sourceURL: source, outputURL: output,
            audioPlan: [], subtitlePlan: .defaultPlan,
            subtitleTracks: []
        )
        let tagIndex = try? XCTUnwrap(args.firstIndex(of: "-tag:v:0"))
        XCTAssertEqual(tagIndex.map { args[$0 + 1] }, "hvc1")
    }

    func testPassthroughAudioCopy() {
        let plan = AudioTrackPlan(source: audioTrack(codec: "ac3", index: 0),
                                  include: true, action: .passthrough)
        let args = MP4Muxer.buildArguments(
            videoURL: video, frameRate: 24,
            sourceURL: source, outputURL: output,
            audioPlan: [plan], subtitlePlan: .defaultPlan,
            subtitleTracks: []
        )
        XCTAssertTrue(args.contains("1:a:0"))
        XCTAssertTrue(args.contains("-c:a:0"))
        XCTAssertTrue(args.contains("copy"))
    }

    func testDolbyStereoDownmixUsesAC3192kAndPLIIFilter() {
        let plan = AudioTrackPlan(source: audioTrack(codec: "truehd", index: 0),
                                  include: true, action: .downmixDolbyStereo)
        let args = MP4Muxer.buildArguments(
            videoURL: video, frameRate: 24,
            sourceURL: source, outputURL: output,
            audioPlan: [plan], subtitlePlan: .defaultPlan,
            subtitleTracks: []
        )
        XCTAssertTrue(args.contains("ac3"))
        XCTAssertTrue(args.contains("192k"))
        XCTAssertTrue(args.contains(DownmixMatrix.proLogicIIFilter))
    }

    func testExcludedAudioIsSkipped() {
        let drop = AudioTrackPlan(source: audioTrack(codec: "ac3", index: 0),
                                  include: false, action: .passthrough)
        let keep = AudioTrackPlan(source: audioTrack(codec: "ac3", index: 1),
                                  include: true, action: .passthrough)
        let args = MP4Muxer.buildArguments(
            videoURL: video, frameRate: 24,
            sourceURL: source, outputURL: output,
            audioPlan: [drop, keep], subtitlePlan: .defaultPlan,
            subtitleTracks: []
        )
        // Only the second audio should be mapped.
        XCTAssertFalse(args.contains("1:a:0"))
        XCTAssertTrue(args.contains("1:a:1"))
    }

    func testTextSubsAreCopiedAsMovText_GraphicalAreDropped() {
        let subs = [
            subTrack(codec: "subrip", index: 0, lang: "eng"),
            subTrack(codec: "hdmv_pgs_subtitle", index: 1, lang: "chi"),
        ]
        var plan = SubtitlePlan.defaultPlan
        plan.defaultLanguage = "eng"

        let args = MP4Muxer.buildArguments(
            videoURL: video, frameRate: 24,
            sourceURL: source, outputURL: output,
            audioPlan: [],
            subtitlePlan: plan,
            subtitleTracks: subs
        )
        XCTAssertTrue(args.contains("1:s:0"))
        XCTAssertFalse(args.contains("1:s:1"))
        XCTAssertTrue(args.contains("mov_text"))
        XCTAssertTrue(args.contains("-disposition:s:0"))
        XCTAssertTrue(args.contains("default+forced"))
    }

    func testExternalSoftSubIsDefaultAlongsideEmbeddedSubtitle() {
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .embedSoft(url: URL(fileURLWithPath: "/tmp/subs.srt"))
        plan.defaultLanguage = "eng"
        let args = MP4Muxer.buildArguments(
            videoURL: video, frameRate: 24,
            sourceURL: source, outputURL: output,
            audioPlan: [], subtitlePlan: plan,
            subtitleTracks: [subTrack(codec: "subrip", index: 0, lang: "eng")]
        )
        XCTAssertTrue(args.contains("/tmp/subs.srt"))
        XCTAssertTrue(args.contains("2:s:0"))
        XCTAssertTrue(args.contains("1:s:0"))
        let embeddedDisposition = args.firstIndex(of: "-disposition:s:0")
        let externalDisposition = args.firstIndex(of: "-disposition:s:1")
        XCTAssertEqual(embeddedDisposition.map { args[$0 + 1] }, "-default")
        XCTAssertEqual(externalDisposition.map { args[$0 + 1] }, "default")
    }
}
