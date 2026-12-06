import XCTest
@testable import Cinch

final class MP4MuxerTests: XCTestCase {
    private let video = URL(fileURLWithPath: "/tmp/cinch.hevc")
    private let source = URL(fileURLWithPath: "/tmp/in.mkv")
    private let tracksURL = URL(fileURLWithPath: "/tmp/cinch.tracks.mp4")
    private let output = URL(fileURLWithPath: "/tmp/out.mp4")

    private func audioTrack(codec: String, index: Int, channels: Int = 2, lang: String? = "eng") -> AudioTrack {
        AudioTrack(
            index: index, codec: codec, channels: channels,
            channelLayout: channels >= 6 ? "5.1" : "stereo",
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

    private func trackArgs(
        _ audio: [AudioTrackPlan], subtitlePlan: SubtitlePlan = .defaultPlan, subs: [SubtitleTrack] = []
    ) -> [String]? {
        MP4Muxer.buildTrackArguments(
            sourceURL: source, outputURL: tracksURL,
            audioPlan: audio, subtitlePlan: subtitlePlan, subtitleTracks: subs
        )
    }

    private func value(after flag: String, in args: [String]) -> String? {
        args.firstIndex(of: flag).map { args[$0 + 1] }
    }

    // MARK: - Track stage

    func testNoTracksMeansNoTrackStage() {
        XCTAssertNil(trackArgs([]))
    }

    func testPassthroughAudioCopy() throws {
        let plan = AudioTrackPlan(source: audioTrack(codec: "ac3", index: 0), include: true, action: .passthrough)
        let args = try XCTUnwrap(trackArgs([plan]))
        XCTAssertTrue(args.contains("0:a:0"))
        XCTAssertEqual(value(after: "-c:a:0", in: args), "copy")
        XCTAssertEqual(args.suffix(3), ["-f", "mp4", tracksURL.path])
    }

    func testDolbyStereoDownmixUsesAC3192kAndPLIIFilter() throws {
        let plan = AudioTrackPlan(source: audioTrack(codec: "truehd", index: 0, channels: 8),
                                  include: true, action: .downmixDolbyStereo)
        let args = try XCTUnwrap(trackArgs([plan]))
        XCTAssertEqual(value(after: "-c:a:0", in: args), "ac3")
        XCTAssertEqual(value(after: "-b:a:0", in: args), "192k")
        XCTAssertEqual(value(after: "-filter:a:0", in: args), DownmixMatrix.proLogicIIFilter)
    }

    func testManualTrueHDPassthroughIsConvertedInsteadOfBreakingTheMux() throws {
        let plan = AudioTrackPlan(source: audioTrack(codec: "truehd", index: 0, channels: 8),
                                  include: true, action: .passthrough)
        let args = try XCTUnwrap(trackArgs([plan]))
        XCTAssertEqual(value(after: "-c:a:0", in: args), "ac3")
        XCTAssertEqual(value(after: "-filter:a:0", in: args), DownmixMatrix.surround51Filter)
        XCTAssertFalse(args.contains("copy"))
    }

    func testExcludedAudioIsSkipped() throws {
        let drop = AudioTrackPlan(source: audioTrack(codec: "ac3", index: 0), include: false, action: .passthrough)
        let keep = AudioTrackPlan(source: audioTrack(codec: "ac3", index: 1), include: true, action: .passthrough)
        let args = try XCTUnwrap(trackArgs([drop, keep]))
        XCTAssertFalse(args.contains("0:a:0"))
        XCTAssertTrue(args.contains("0:a:1"))
    }

    func testTextSubsBecomeMovText_GraphicalAreDropped() throws {
        let subs = [subTrack(codec: "subrip", index: 0, lang: "eng"),
                    subTrack(codec: "hdmv_pgs_subtitle", index: 1, lang: "chi")]
        let args = try XCTUnwrap(trackArgs([], subs: subs))
        XCTAssertTrue(args.contains("0:s:0"))
        XCTAssertFalse(args.contains("0:s:1"))
        XCTAssertEqual(value(after: "-c:s:0", in: args), "mov_text")
    }

    func testExternalSoftSubIsSecondInput() throws {
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .embedSoft(url: URL(fileURLWithPath: "/tmp/subs.srt"))
        let args = try XCTUnwrap(trackArgs([], subtitlePlan: plan, subs: [subTrack(codec: "subrip", index: 0, lang: "eng")]))
        XCTAssertTrue(args.contains("/tmp/subs.srt"))
        XCTAssertTrue(args.contains("1:s:0"))
        XCTAssertEqual(value(after: "-c:s:1", in: args), "mov_text")
    }

    // MARK: - Final stage

    private func finalArgs(
        tracks: PreparedTracks?, subtitlePlan: SubtitlePlan = .defaultPlan, subs: [SubtitleTrack] = []
    ) -> [String] {
        MP4Muxer.buildFinalArguments(
            videoURL: video, frameRate: 24, tracks: tracks, outputURL: output,
            subtitlePlan: subtitlePlan, subtitleTracks: subs
        )
    }

    func testFinalArgsIncludeFaststartAndHvc1() {
        let args = finalArgs(tracks: nil)
        XCTAssertTrue(args.contains("+faststart"))
        XCTAssertEqual(value(after: "-tag:v:0", in: args), "hvc1")
        XCTAssertEqual(args.suffix(3), ["-f", "mp4", output.path])
        XCTAssertFalse(args.contains("1:a?"))
    }

    func testFinalArgsCopyPreparedTracksAndKeepTheirOffset() {
        let tracks = PreparedTracks(url: tracksURL, startOffset: 0.5, bytes: 1000)
        let args = finalArgs(tracks: tracks)
        XCTAssertEqual(value(after: "-itsoffset", in: args), "0.500000")
        XCTAssertTrue(args.contains(tracksURL.path))
        XCTAssertTrue(args.contains("1:a?"))
        XCTAssertTrue(args.contains("1:s?"))
        XCTAssertEqual(value(after: "-c:a", in: args), "copy")
    }

    func testNoOffsetFlagWhenTracksStartWithVideo() {
        let args = finalArgs(tracks: PreparedTracks(url: tracksURL, startOffset: 0, bytes: 1))
        XCTAssertFalse(args.contains("-itsoffset"))
    }

    func testDefaultLanguageSubtitleIsDefaultForced() {
        var plan = SubtitlePlan.defaultPlan
        plan.defaultLanguage = "eng"
        let subs = [subTrack(codec: "subrip", index: 0, lang: "chi"), subTrack(codec: "subrip", index: 1, lang: "eng")]
        let args = finalArgs(tracks: PreparedTracks(url: tracksURL, startOffset: 0, bytes: 1), subtitlePlan: plan, subs: subs)
        XCTAssertEqual(value(after: "-disposition:s:0", in: args), "0")
        XCTAssertEqual(value(after: "-disposition:s:1", in: args), "default+forced")
    }

    func testExternalSoftSubIsDefaultAlongsideEmbeddedSubtitle() {
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .embedSoft(url: URL(fileURLWithPath: "/tmp/subs.srt"))
        plan.defaultLanguage = "eng"
        let args = finalArgs(tracks: PreparedTracks(url: tracksURL, startOffset: 0, bytes: 1),
                             subtitlePlan: plan, subs: [subTrack(codec: "subrip", index: 0, lang: "eng")])
        XCTAssertEqual(value(after: "-disposition:s:0", in: args), "0")
        XCTAssertEqual(value(after: "-disposition:s:1", in: args), "default")
    }
}
