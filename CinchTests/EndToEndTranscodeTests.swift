import AVFoundation
import XCTest
@testable import Cinch

/// Runs the real pipeline (probe → analyze → encode → mux) with the embedded ffmpeg on a
/// small generated HDR10 clip. Skipped when the binaries aren't bundled.
final class EndToEndTranscodeTests: XCTestCase {
    private var workDir: URL!

    override func setUp() async throws {
        _ = try? FFmpegBinary.ffmpeg()
        guard (try? FFmpegBinary.ffmpeg()) != nil, (try? FFmpegBinary.ffprobe()) != nil else {
            throw XCTSkip("embedded ffmpeg/ffprobe not available")
        }
        workDir = FileManager.default.temporaryDirectory.appendingPathComponent("cinch-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
    }

    // MARK: - Fixtures

    private func makeHDR10Clip(seconds: Int, noise: Int? = nil, crf: Int = 28) async throws -> MediaFile {
        let url = workDir.appendingPathComponent("source.mkv")
        let x265 = "hdr10=1:repeat-headers=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:"
            + "master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,50):"
            + "max-cll=1000,400:log-level=error"
        try await FFmpegProcess.run(arguments: [
            "-v", "error", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
            "-t", "\(seconds)", "-map", "0:v", "-map", "1:a",
        ] + (noise.map { ["-vf", "noise=alls=\($0):allf=t"] } ?? []) + [
            "-c:v", "libx265", "-preset", "ultrafast", "-crf", "\(crf)", "-pix_fmt", "yuv420p10le", "-x265-params", x265,
            "-c:a", "ac3", url.path
        ])
        let metadata = try await Probe.probe(url: url)
        return MediaFile(
            url: url, metadata: metadata, state: .ready,
            audioPlan: AudioTrackPlanner.plan(metadata.audioTracks),
            subtitlePlan: SubtitlePlanner.plan(metadata.subtitleTracks)
        )
    }

    private func job(for file: MediaFile, tier: EncoderTier, targetSizeMB: Int = 20) -> TranscodeJob {
        TranscodeJob(
            input: file, outputURL: workDir.appendingPathComponent("out.mp4"),
            tier: tier, targetSizeMB: targetSizeMB,
            audioPlan: file.audioPlan, subtitlePlan: file.subtitlePlan
        )
    }

    private func firstFrameSideData(_ url: URL) async throws -> String {
        let data = try await FFprobeProcess.run(arguments: [
            // x265 output uses B-frames: the decoder needs several packets before frame 0 comes out.
            "-v", "error", "-select_streams", "v:0", "-read_intervals", "%+#10",
            // ffprobe keeps only the last -show_entries, so both sections go in one.
            "-show_frames", "-show_entries", "frame=side_data_list:stream=codec_tag_string,pix_fmt",
            "-of", "json", url.path
        ])
        return String(decoding: data, as: UTF8.self)
    }

    private func assertPlayableHDRMP4(_ url: URL, file: StaticString = #filePath, line: UInt = #line) async throws {
        let probe = try await firstFrameSideData(url)
        XCTAssertTrue(probe.contains("\"hvc1\""), "video must be tagged hvc1", file: file, line: line)
        XCTAssertTrue(probe.contains("yuv420p10le"), "must stay 10-bit", file: file, line: line)
        XCTAssertTrue(probe.contains("Mastering display metadata"), "mastering display lost", file: file, line: line)
        XCTAssertTrue(probe.contains("Content light level metadata"), "CLL lost", file: file, line: line)

        let asset = AVURLAsset(url: url)
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable, "AVFoundation can't play the output", file: file, line: line)
    }

    private func leftovers() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: workDir.path)) ?? []
        return names.filter { !$0.hasPrefix("source") && $0 != "out.mp4" && !$0.hasSuffix(".srt") }
    }

    // MARK: - Tests

    func testFastTierProducesPlayableHDR10MP4() async throws {
        let file = try await makeHDR10Clip(seconds: 2)
        let session = TranscodeSession(encoder: VideoToolboxFFmpegEncoder(tempDirectory: workDir), tempDirectory: workDir)
        let output = try await session.run(job: job(for: file, tier: .fast)) { _ in }

        try await assertPlayableHDRMP4(output)
        XCTAssertEqual(leftovers(), [], "intermediate files left behind")
    }

    /// The primary encoder alone, so a silent failure can't hide behind the fallback.
    private func fastSession() -> TranscodeSession {
        TranscodeSession(encoder: ConstantQualityEncoder(tempDirectory: workDir), tempDirectory: workDir)
    }

    private func fileBytes(_ url: URL) throws -> Double {
        Double((try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
    }

    /// 120 s gives several chunks, so the closed loop actually runs. The source is near-visually-
    /// lossless (crf 16) with light noise: that keeps 0.9 x source bitrate (the encoder's per-chunk
    /// cap) above the target and keeps the quality floor (level 46) below it. At 80 MB the output
    /// measured 0.93-0.99 x target for targets 68, 72, 80 and 92 MB.
    func testFastTierConstantQualityHDR10() async throws {
        let file = try await makeHDR10Clip(seconds: 120, noise: 4, crf: 16)
        let targetMB = 80
        let output = try await fastSession().run(job: job(for: file, tier: .fast, targetSizeMB: targetMB)) { _ in }

        try await assertPlayableHDRMP4(output)
        let target = Double(targetMB) * 1024 * 1024
        let size = try fileBytes(output)
        XCTAssertLessThanOrEqual(size, target * 1.005, "over budget")
        XCTAssertGreaterThanOrEqual(size, target * 0.9, "budget badly under-used")
        XCTAssertEqual(leftovers(), [], "intermediate files left behind")

        // A/V sync after concatenating chunks and muxing: every source frame once, and the video
        // ends with the audio.
        let sourceFrames = try await videoFrameCount(file.url)
        XCTAssertEqual(sourceFrames, 120 * 24, "precondition: source frame count")
        let outputFrames = try await videoFrameCount(output)
        XCTAssertEqual(outputFrames, sourceFrames, "frames lost or duplicated at chunk boundaries")
        let out = try await streams(output)
        let videoDuration = try XCTUnwrap(Double(out.first { $0["codec_type"] == "video" }?["duration"] ?? ""))
        let audioDuration = try XCTUnwrap(Double(out.first { $0["codec_type"] == "audio" }?["duration"] ?? ""))
        XCTAssertLessThan(abs(videoDuration - audioDuration), 1.0 / 24,
                          "video \(videoDuration) s vs audio \(audioDuration) s")
    }

    private func videoFrameCount(_ url: URL) async throws -> Int {
        let data = try await FFprobeProcess.run(arguments: [
            "-v", "error", "-select_streams", "v:0", "-count_packets",
            "-show_entries", "stream=nb_read_packets", "-of", "csv=p=0", url.path
        ])
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return try XCTUnwrap(Int(text), "ffprobe said \(text)")
    }

    func testFastTierSDR8Bit() async throws {
        // The bundled ffmpeg has no libx264; h264_videotoolbox makes the 8-bit H.264 source.
        let url = workDir.appendingPathComponent("source.mp4")
        try await FFmpegProcess.run(arguments: [
            "-v", "error", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
            "-t", "10", "-map", "0:v", "-map", "1:a",
            "-c:v", "h264_videotoolbox", "-b:v", "8M", "-pix_fmt", "yuv420p",
            "-c:a", "aac", url.path
        ])
        let file = try await mediaFile(url)
        XCTAssertEqual(file.metadata?.video.bitDepth, 8)

        let targetMB = 8
        let output = try await fastSession().run(job: job(for: file, tier: .fast, targetSizeMB: targetMB)) { _ in }

        let probe = try await firstFrameSideData(output)
        XCTAssertTrue(probe.contains("\"hvc1\""), "video must be tagged hvc1")
        XCTAssertTrue(probe.contains("yuv420p10le"), "must be 10-bit")
        let playable = try await AVURLAsset(url: output).load(.isPlayable)
        XCTAssertTrue(playable)
        XCTAssertLessThanOrEqual(try fileBytes(output), Double(targetMB) * 1024 * 1024 * 1.005)
    }

    func testPreciseTierProducesPlayableHDR10MP4AndCleansStats() async throws {
        let file = try await makeHDR10Clip(seconds: 2)
        let session = TranscodeSession(encoder: SoftwareEncoder(preset: .medium, tempDirectory: workDir), tempDirectory: workDir)
        let output = try await session.run(job: job(for: file, tier: .precise)) { _ in }

        try await assertPlayableHDRMP4(output)
        XCTAssertEqual(leftovers(), [], "x265 stats / cutree / hevc left behind")
    }

    func testCancelLeavesNoOutputOrIntermediates() async throws {
        let file = try await makeHDR10Clip(seconds: 20)
        let session = TranscodeSession(encoder: SoftwareEncoder(preset: .medium, tempDirectory: workDir), tempDirectory: workDir)
        let started = expectation(description: "encoding started")
        started.assertForOverFulfill = false

        let preciseJob = job(for: file, tier: .precise)
        let task = Task {
            try await session.run(job: preciseJob) { progress in
                if case .encoding = progress.stage { started.fulfill() }
            }
        }
        await fulfillment(of: [started], timeout: 30)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch let error as TranscodeError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: workDir.appendingPathComponent("out.mp4").path))
        XCTAssertEqual(leftovers(), [])
        XCTAssertFalse(ProcessRegistry.shared.hasRunning)
    }

    // MARK: - Audio, sync, subtitles

    private func mediaFile(_ url: URL) async throws -> MediaFile {
        let metadata = try await Probe.probe(url: url)
        return MediaFile(
            url: url, metadata: metadata, state: .ready,
            audioPlan: AudioTrackPlanner.plan(metadata.audioTracks),
            subtitlePlan: SubtitlePlanner.plan(metadata.subtitleTracks)
        )
    }

    private func streams(_ url: URL) async throws -> [[String: String]] {
        let data = try await FFprobeProcess.run(arguments: [
            "-v", "error", "-show_entries", "stream=codec_type,codec_name,start_time,duration",
            "-of", "json", url.path
        ])
        struct Stream: Decodable {
            let codec_type: String?, codec_name: String?, start_time: String?, duration: String?
        }
        struct Out: Decodable { let streams: [Stream] }
        return try JSONDecoder().decode(Out.self, from: data).streams.map { s in
            ["codec_type": s.codec_type, "codec_name": s.codec_name,
             "start_time": s.start_time, "duration": s.duration].compactMapValues { $0 }
        }
    }

    private func meanVolume(_ url: URL) async throws -> Double {
        final class Log: @unchecked Sendable {
            private let lock = NSLock()
            private var text = ""
            func append(_ chunk: String) { lock.withLock { text += chunk } }
            var value: String { lock.withLock { text } }
        }
        let log = Log()
        try await FFmpegProcess.run(arguments: [
            "-hide_banner", "-i", url.path, "-map", "0:a:0", "-af", "volumedetect", "-f", "null", "-"
        ], onStderrChunk: { chunk in log.append(String(decoding: chunk, as: UTF8.self)) })
        let line = try XCTUnwrap(log.value.split(separator: "\n").first { $0.contains("mean_volume:") })
        let number = line.split(separator: ":").last!.replacingOccurrences(of: "dB", with: "")
        return try XCTUnwrap(Double(number.trimmingCharacters(in: .whitespaces)))
    }

    func testSevenOneDownmixKeepsSurroundContent() async throws {
        // Tone only in BL and SL — the old matrix subtracted one from the other.
        let source = workDir.appendingPathComponent("source-71.mka")
        let tone = "0.5*sin(2*PI*440*t)"
        try await FFmpegProcess.run(arguments: [
            "-v", "error", "-y", "-f", "lavfi",
            "-i", "aevalsrc=0|0|0|0|\(tone)|0|\(tone)|0:c=7.1:s=48000:d=3",
            "-c:a", "flac", source.path
        ])
        let track = AudioTrack(index: 0, codec: "flac", channels: 8, channelLayout: "7.1",
                               sampleRate: 48000, bitrate: nil, language: nil, title: nil,
                               isDefault: true, isCommentary: false, isAtmos: false)
        let plan = AudioTrackPlan(source: track, include: true, action: .downmixDolbyStereo)
        let tracks = try await FFmpegMuxer().prepareTracks(
            sourceURL: source, outputURL: workDir.appendingPathComponent("out.mp4"),
            duration: 3, audioPlan: [plan], subtitlePlan: .defaultPlan, subtitleTracks: []
        ) { _, _, _ in }
        let prepared = try XCTUnwrap(tracks)
        XCTAssertGreaterThan(prepared.bytes, 0)
        let volume = try await meanVolume(prepared.url)
        XCTAssertGreaterThan(volume, -20, "surround content cancelled in the downmix")
    }

    func testLateVideoStartStaysInSync() async throws {
        // Video starts 1 s after the audio.
        let plain = try await makeHDR10Clip(seconds: 3)
        let late = workDir.appendingPathComponent("source-late.mkv")
        try await FFmpegProcess.run(arguments: [
            "-v", "error", "-y", "-itsoffset", "1", "-i", plain.url.path,
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=4",
            "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-c:a", "ac3", late.path
        ])
        let file = try await mediaFile(late)
        let session = TranscodeSession(encoder: VideoToolboxFFmpegEncoder(tempDirectory: workDir), tempDirectory: workDir)
        let output = try await session.run(job: job(for: file, tier: .fast)) { _ in }

        func end(_ s: [String: String]) -> Double {
            (Double(s["start_time"] ?? "") ?? 0) + (Double(s["duration"] ?? "") ?? 0)
        }
        let out = try await streams(output)
        let video = try XCTUnwrap(out.first { $0["codec_type"] == "video" })
        let audio = try XCTUnwrap(out.first { $0["codec_type"] == "audio" })
        XCTAssertEqual(end(video), end(audio), accuracy: 0.15, "video lost its 1 s start offset")
        XCTAssertEqual(leftovers(), [])
    }

    func testGBKExternalSubtitleSoftEmbeds() async throws {
        let file = try await makeHDR10Clip(seconds: 2)
        let srt = workDir.appendingPathComponent("中文.srt")
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        try XCTUnwrap("1\n00:00:00,000 --> 00:00:01,500\n你好，世界\n".data(using: gb18030)).write(to: srt)

        var gbkJob = job(for: file, tier: .fast)
        gbkJob.subtitlePlan.externalSubtitle = .embedSoft(url: srt)
        let session = TranscodeSession(encoder: VideoToolboxFFmpegEncoder(tempDirectory: workDir), tempDirectory: workDir)
        let output = try await session.run(job: gbkJob) { _ in }

        let out = try await streams(output)
        XCTAssertEqual(out.filter { $0["codec_type"] == "subtitle" }.map { $0["codec_name"] }, ["mov_text"])
        XCTAssertEqual(leftovers(), [])
    }

    func testDTSSourceIsConvertedForApplePlayback() async throws {
        let source = workDir.appendingPathComponent("source-dts.mkv")
        let plain = try await makeHDR10Clip(seconds: 2)
        try await FFmpegProcess.run(arguments: [
            "-v", "error", "-y", "-i", plain.url.path,
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=2",
            "-map", "0:v", "-map", "1:a", "-c:v", "copy",
            "-c:a", "dca", "-strict", "-2", "-ac", "6", source.path
        ])
        let file = try await mediaFile(source)
        XCTAssertEqual(file.metadata?.audioTracks.first?.codec, "dts")
        var dtsJob = job(for: file, tier: .fast)
        dtsJob.audioPlan = dtsJob.audioPlan.map { plan in
            var forced = plan
            forced.action = .passthrough   // what a user could pick before
            return forced
        }
        let session = TranscodeSession(encoder: VideoToolboxFFmpegEncoder(tempDirectory: workDir), tempDirectory: workDir)
        let output = try await session.run(job: dtsJob) { _ in }

        let out = try await streams(output)
        XCTAssertEqual(out.first { $0["codec_type"] == "audio" }?["codec_name"], "ac3")
        let playable = try await AVURLAsset(url: output).load(.isPlayable)
        XCTAssertTrue(playable)
    }
}
