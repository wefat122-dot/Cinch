import XCTest
@testable import Cinch

final class ChunkArgumentsTests: XCTestCase {
    private func job(fps: Double, hdr: Bool = false, leadIn: TimeInterval = 0) -> TranscodeJob {
        let video = VideoStream(
            codec: "hevc", width: 3840, height: 2160, frameRate: fps, bitDepth: 10,
            pixelFormat: "yuv420p10le",
            colorPrimaries: hdr ? "bt2020" : nil, colorTransfer: hdr ? "smpte2084" : nil,
            colorSpace: hdr ? "bt2020nc" : nil, hdr10Metadata: nil, leadIn: leadIn
        )
        let metadata = MediaMetadata(
            duration: 100, fileSize: 1, container: "matroska", video: video,
            audioTracks: [], subtitleTracks: [], chapters: []
        )
        let file = MediaFile(url: URL(fileURLWithPath: "/in.mkv"), metadata: metadata, state: .ready)
        return TranscodeJob(input: file, outputURL: URL(fileURLWithPath: "/out.mp4"))
    }

    private func value(_ flag: String, in args: [String]) -> String? {
        args.firstIndex(of: flag).map { args[$0 + 1] }
    }

    func testMiddleChunkArguments() {
        let args = FFmpegChunkEncoder.arguments(
            job: job(fps: 24000.0 / 1001),
            chunk: EncodeChunk(startFrame: 300, frameCount: 400, isLast: false),
            level: 62, filter: nil, output: URL(fileURLWithPath: "/o.hevc"))
        XCTAssertEqual(value("-ss", in: args), "12.491646")   // (300 - 0.5) * 1001 / 24000
        XCTAssertEqual(value("-frames:v", in: args), "400")
        XCTAssertEqual(value("-q:v", in: args), "62")
        XCTAssertEqual(value("-prio_speed", in: args), "0")
        XCTAssertEqual(value("-g", in: args), "96")
        XCTAssertEqual(value("-fps_mode", in: args), "cfr")
        XCTAssertFalse(args.contains("-b:v"))
        XCTAssertEqual(value("-vf", in: args), "setpts=PTS-0.020854/TB", "half a frame back to PTS 0")
        XCTAssertLessThan(args.firstIndex(of: "-ss")!, args.firstIndex(of: "-i")!, "-ss must be an input option")
        XCTAssertEqual(args.last, "/o.hevc")
    }

    func testFirstAndLastChunkOmitSeekAndFrames() {
        let first = FFmpegChunkEncoder.arguments(
            job: job(fps: 24), chunk: EncodeChunk(startFrame: 0, frameCount: 300, isLast: false),
            level: 60, filter: "scale=w=1920:h=1080", output: URL(fileURLWithPath: "/o.hevc"))
        XCTAssertFalse(first.contains("-ss"))
        XCTAssertEqual(value("-frames:v", in: first), "300")
        XCTAssertEqual(value("-vf", in: first), "scale=w=1920:h=1080")

        let last = FFmpegChunkEncoder.arguments(
            job: job(fps: 24), chunk: EncodeChunk(startFrame: 700, frameCount: 259, isLast: true),
            level: 60, filter: nil, output: URL(fileURLWithPath: "/o.hevc"))
        XCTAssertNotNil(value("-ss", in: last))
        XCTAssertFalse(last.contains("-frames:v"))

        let scaled = FFmpegChunkEncoder.arguments(
            job: job(fps: 24), chunk: EncodeChunk(startFrame: 700, frameCount: 259, isLast: true),
            level: 60, filter: "scale=w=1920:h=1080", output: URL(fileURLWithPath: "/o.hevc"))
        XCTAssertEqual(value("-vf", in: scaled), "setpts=PTS-0.020833/TB,scale=w=1920:h=1080",
                       "aligned before any other filter")
    }

    func testAlignmentFilter() {
        XCTAssertNil(FFmpegChunkEncoder.alignmentFilter(startFrame: 0, frameRate: 24))
        XCTAssertEqual(FFmpegChunkEncoder.alignmentFilter(startFrame: 1440, frameRate: 24), "setpts=PTS-0.020833/TB")
    }

    func testColorArgumentsAreIncluded() {
        let args = FFmpegChunkEncoder.arguments(
            job: job(fps: 24, hdr: true), chunk: EncodeChunk(startFrame: 0, frameCount: 10, isLast: true),
            level: 60, filter: nil, output: URL(fileURLWithPath: "/o.hevc"))
        XCTAssertEqual(value("-color_primaries", in: args), "bt2020")
        XCTAssertEqual(value("-color_trc", in: args), "smpte2084")
        XCTAssertEqual(value("-colorspace", in: args), "bt2020nc")
    }

    func testParseDupCount() {
        let stats = "frame=    1 fps=0.0 q=-0.0 Lsize=N/A time=00:00:00.04 bitrate=N/A dup=2 drop=0 speed=19.8x"
        XCTAssertEqual(FFmpegChunkEncoder.parseDupCount(stats), 2)
        XCTAssertEqual(FFmpegChunkEncoder.parseDupCount("frame=    1 fps=0.0 time=00:00:00.04 speed=0.5x"), 0)
        XCTAssertEqual(FFmpegChunkEncoder.parseDupCount("dup=1 drop=0\rframe=1 dup=3 drop=0"), 3, "last report wins")
    }

    func testLeadInProbeArguments() {
        let args = FFmpegChunkEncoder.leadInProbeArguments(url: URL(fileURLWithPath: "/in.mkv"), frameRate: 24)
        XCTAssertEqual(value("-frames:v", in: args), "1")
        XCTAssertEqual(value("-fps_mode", in: args), "cfr")
        XCTAssertEqual(value("-r", in: args), "24.0")
        XCTAssertEqual(value("-f", in: args), "null")
    }

    /// Output slot 300 shows source frame 298 when two copies lead the stream; the seek lands half a
    /// frame before that frame's own time, never on a frame edge.
    func testLeadInMovesSeekOntoSourceFrames() {
        let args = FFmpegChunkEncoder.arguments(
            job: job(fps: 24, leadIn: 0.104),
            chunk: EncodeChunk(startFrame: 300, frameCount: 400, isLast: false),
            level: 62, filter: nil, output: URL(fileURLWithPath: "/o.hevc"), leadInFrames: 2)
        XCTAssertEqual(value("-ss", in: args), "12.499833")   // 0.104 + (298 - 0.5) / 24
        XCTAssertEqual(value("-vf", in: args), "setpts=PTS-0.020833/TB")
        XCTAssertEqual(value("-frames:v", in: args), "400")
    }

    func testChunkSourceTime() {
        XCTAssertEqual(FFmpegChunkEncoder.sourceTime(startFrame: 0, frameRate: 24, leadIn: 0.104, leadInFrames: 2), 0)
        XCTAssertEqual(FFmpegChunkEncoder.sourceTime(startFrame: 300, frameRate: 24, leadIn: 0, leadInFrames: 0),
                       12.5, accuracy: 1e-9)
        XCTAssertEqual(FFmpegChunkEncoder.sourceTime(startFrame: 300, frameRate: 24, leadIn: 0.104, leadInFrames: 2),
                       0.104 + 298.0 / 24, accuracy: 1e-9)
    }

    func testSeekSeconds() {
        XCTAssertEqual(FFmpegChunkEncoder.seekSeconds(startFrame: 0, frameRate: 24), 0)
        XCTAssertEqual(FFmpegChunkEncoder.seekSeconds(startFrame: 300, frameRate: 24000.0 / 1001),
                       299.5 * 1001 / 24000, accuracy: 1e-9)
    }

    func testSubtitleFilterGetsOffset() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cinch-chunkargs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let srt = dir.appendingPathComponent("s.srt")
        try "1\n00:00:00,000 --> 00:00:01,000\nhi\n".write(to: srt, atomically: true, encoding: .utf8)
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .burnIn(url: srt)

        let chain = try XCTUnwrap(VideoFilterBuilder.filterChain(
            subtitlePlan: plan, scaleFilter: nil, pixelFormat: "p010le", video: nil, timeOffset: 12.491646))
        defer { for url in chain.tempFiles { try? FileManager.default.removeItem(at: url) } }
        XCTAssertTrue(chain.filter.hasPrefix("setpts=PTS+12.491646/TB,subtitles=filename="))
        XCTAssertTrue(chain.filter.contains(",setpts=PTS-12.491646/TB,format=p010le"))

        let plain = try XCTUnwrap(VideoFilterBuilder.filterChain(
            subtitlePlan: plan, scaleFilter: nil, pixelFormat: "p010le", video: nil))
        defer { for url in plain.tempFiles { try? FileManager.default.removeItem(at: url) } }
        XCTAssertFalse(plain.filter.contains("setpts"))
    }

    func testOffsetIgnoredWithoutBurnIn() throws {
        let chain = try XCTUnwrap(VideoFilterBuilder.filterChain(
            subtitlePlan: .defaultPlan, scaleFilter: "scale=w=1920:h=1080", pixelFormat: "p010le",
            video: nil, timeOffset: 5))
        XCTAssertEqual(chain.filter, "scale=w=1920:h=1080,format=p010le")   // no setpts
    }
}
