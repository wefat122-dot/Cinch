import XCTest
@testable import Cinch

/// Chunked encodes (own `-q:v`, `-ss` seek, concatenated raw HEVC) must be frame-identical to one
/// single-run encode. Skipped when the embedded ffmpeg isn't available.
final class ChunkedEncodeIntegrationTests: XCTestCase {
    private var workDir: URL!
    private static let chunkStarts = [0, 300, 700]
    private static let chunkLengths = [300, 400]   // last chunk runs to the end

    override func setUp() async throws {
        guard (try? FFmpegBinary.ffmpeg()) != nil, (try? FFmpegBinary.ffprobe()) != nil else {
            throw XCTSkip("embedded ffmpeg/ffprobe not available")
        }
        workDir = FileManager.default.temporaryDirectory.appendingPathComponent("cinch-chunked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    // MARK: - Helpers

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""
        func append(_ data: Data) { lock.withLock { text += String(decoding: data, as: UTF8.self) } }
        var value: String { lock.withLock { text } }
    }

    /// `audio`: an AC-3 track, which starts 5 ms before the video (encoder priming), so the
    /// file starts before the video does.
    /// `videoDelay`: the video input is shifted later by that much (with an AAC track that starts
    /// early), so the file starts well before the first frame.
    private func makeSource(rate: String = "24000/1001", setpts: String? = nil, extra: [String] = [],
                            audio: Bool = false, videoDelay: Double? = nil) async throws -> MediaFile {
        let url = workDir.appendingPathComponent("source.mkv")
        var lavfi = "testsrc2=size=1280x720:rate=\(rate)"
        if let setpts { lavfi += ",setpts='\(setpts)'" }
        let audioCodec = videoDelay == nil ? "ac3" : "aac"
        let audioArgs = audio || videoDelay != nil
            ? ["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-map", "0:v", "-map", "1:a", "-c:a", audioCodec]
            : []
        let delayArgs = videoDelay.map { ["-itsoffset", String($0)] } ?? []
        try await FFmpegProcess.run(arguments: [
            "-v", "error", "-y"] + delayArgs + ["-f", "lavfi", "-i", lavfi] + audioArgs + ["-t", "40"] + extra + [
            "-c:v", "libx265", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le",
            "-x265-params", "log-level=error:keyint=96", url.path
        ])
        let metadata = try await Probe.probe(url: url)
        return MediaFile(url: url, metadata: metadata, state: .ready)
    }

    private func makeSRT() throws -> URL {
        let url = workDir.appendingPathComponent("s.srt")
        try """
        1
        00:00:13,000 --> 00:00:15,000
        Before the boundary

        2
        00:00:29,000 --> 00:00:31,000
        Across the chunk boundary

        """.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Reference: one run over the whole source, hand-written arguments independent of `FFmpegChunkEncoder`.
    private func singleRun(file: MediaFile, filter: String?) async throws -> URL {
        let out = workDir.appendingPathComponent("single.hevc")
        let rate = try XCTUnwrap(file.metadata?.video.frameRate)
        var args = ["-y", "-hide_banner", "-i", file.url.path, "-map", "0:v:0",
                    "-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-pix_fmt", "p010le",
                    "-q:v", "80", "-prio_speed", "0", "-g", "\(Int((rate * 4).rounded()))", "-allow_sw", "0",
                    "-fps_mode", "cfr", "-r", String(rate)]
        if let filter { args += ["-vf", filter] }
        args += ["-an", "-sn", "-f", "hevc", out.path]
        try await FFmpegProcess.run(arguments: args)
        return out
    }

    private func chunkedRun(file: MediaFile, subtitle: URL?) async throws -> URL {
        var plan = SubtitlePlan.defaultPlan
        if let subtitle { plan.externalSubtitle = .burnIn(url: subtitle) }
        let job = TranscodeJob(input: file, outputURL: workDir.appendingPathComponent("out.mp4"), subtitlePlan: plan)
        let encoder = FFmpegChunkEncoder()
        let chunks = Self.chunkStarts.enumerated().map { index, start -> EncodeChunk in
            let isLast = index == Self.chunkStarts.count - 1
            return EncodeChunk(startFrame: start, frameCount: isLast ? 259 : Self.chunkLengths[index], isLast: isLast)
        }
        let combined = workDir.appendingPathComponent("chunks.hevc")
        FileManager.default.createFile(atPath: combined.path, contents: nil)
        let handle = try FileHandle(forWritingTo: combined)
        defer { try? handle.close() }
        for (index, chunk) in chunks.enumerated() {
            let part = workDir.appendingPathComponent("chunk\(index).hevc")
            let bytes = try await encoder.encode(chunk: chunk, level: 80, job: job, output: part) { _ in }
            XCTAssertGreaterThan(bytes, 0)
            try handle.write(contentsOf: Data(contentsOf: part))
        }
        return combined
    }

    private func frameCount(_ url: URL, rate: String) async throws -> Int {
        let data = try await FFprobeProcess.run(arguments: [
            "-v", "error", "-count_frames", "-select_streams", "v:0", "-framerate", rate,
            "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", url.path
        ])
        return try XCTUnwrap(Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private func minPSNR(_ a: URL, _ b: URL, rate: String) async throws -> Double {
        let log = Log()
        try await FFmpegProcess.run(arguments: [
            "-hide_banner", "-r", rate, "-i", a.path, "-r", rate, "-i", b.path,
            "-lavfi", "[0:v][1:v]psnr", "-f", "null", "-"
        ], onStderrChunk: { log.append($0) })
        let line = try XCTUnwrap(log.value.split(separator: "\n").last { $0.contains("PSNR") && $0.contains("min:") })
        let min = try XCTUnwrap(line.components(separatedBy: "min:").dropFirst().first?
            .split(separator: " ").first.flatMap { Double($0) })
        return min
    }

    private func assertFrameIdentical(file: MediaFile, subtitle: URL? = nil,
                                      line: UInt = #line) async throws {
        var filter: String?
        var temps: [URL] = []
        if let subtitle {
            var plan = SubtitlePlan.defaultPlan
            plan.externalSubtitle = .burnIn(url: subtitle)
            let chain = try XCTUnwrap(VideoFilterBuilder.filterChain(
                subtitlePlan: plan, scaleFilter: nil, pixelFormat: "p010le", video: file.metadata?.video))
            filter = chain.filter
            temps = chain.tempFiles
        }
        defer { for url in temps { try? FileManager.default.removeItem(at: url) } }

        let single = try await singleRun(file: file, filter: filter)
        let chunked = try await chunkedRun(file: file, subtitle: subtitle)
        let rate = "24000/1001"
        let singleFrames = try await frameCount(single, rate: rate)
        let chunkedFrames = try await frameCount(chunked, rate: rate)
        XCTAssertEqual(chunkedFrames, singleFrames, line: line)
        let psnr = try await minPSNR(single, chunked, rate: rate)
        print("CHUNKED-RESULT frames single=\(singleFrames) chunked=\(chunkedFrames) minPSNR=\(psnr)")
        XCTAssertGreaterThan(psnr, 50, line: line)
    }

    // MARK: - Tests

    func testChunkedMatchesSingleRunAt23976() async throws {
        try await assertFrameIdentical(file: try await makeSource())
    }

    func testChunkedMatchesSingleRunForVFR() async throws {
        let file = try await makeSource(rate: "24", setpts: "N/(24*TB)+0.004*sin(N)")
        try await assertFrameIdentical(file: file)
    }

    func testChunkedMatchesSingleRunWithStartOffset() async throws {
        try await assertFrameIdentical(file: try await makeSource(extra: ["-output_ts_offset", "1.5"]))
    }

    /// The file starts before the video (audio priming): ffmpeg adds the file's start time to the
    /// chunk's `-ss`, which used to push the first frame past half a frame, so `-fps_mode cfr`
    /// duplicated it and every chunk after the first was a frame late.
    func testChunkedMatchesSingleRunWhenAudioStartsFirst() async throws {
        let file = try await makeSource(rate: "24", audio: true)
        XCTAssertEqual(file.metadata?.audioTracks.count, 1, "precondition: has audio")
        try await assertFrameIdentical(file: file)
    }

    /// The first frame comes ~2.5 frames after the file starts: a single run leads with copies of
    /// it, so output slots and source frames differ by those copies, and a seek computed from slots
    /// lands on a frame edge (one frame repeated at every boundary).
    func testChunkedMatchesSingleRunWhenVideoStartsLate() async throws {
        let file = try await makeSource(videoDelay: 0.0625)
        let leadIn = try XCTUnwrap(file.metadata?.video.leadIn)
        XCTAssertGreaterThan(leadIn, 0.5 / 24, "precondition: video starts more than half a frame late")
        try await assertFrameIdentical(file: file)
    }

    func testBurnInWhenVideoStartsLate() async throws {
        try await assertFrameIdentical(file: try await makeSource(videoDelay: 0.0625), subtitle: try makeSRT())
    }

    func testBurnInAcrossChunkBoundary() async throws {
        try await assertFrameIdentical(file: try await makeSource(), subtitle: try makeSRT())
    }
}
