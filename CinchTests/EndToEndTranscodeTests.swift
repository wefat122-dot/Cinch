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

    private func makeHDR10Clip(seconds: Int) async throws -> MediaFile {
        let url = workDir.appendingPathComponent("source.mkv")
        let x265 = "hdr10=1:repeat-headers=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:"
            + "master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,50):"
            + "max-cll=1000,400:log-level=error"
        try await FFmpegProcess.run(arguments: [
            "-v", "error", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=24",
            "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000",
            "-t", "\(seconds)", "-map", "0:v", "-map", "1:a",
            "-c:v", "libx265", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le", "-x265-params", x265,
            "-c:a", "ac3", url.path
        ])
        let metadata = try await Probe.probe(url: url)
        return MediaFile(
            url: url, metadata: metadata, state: .ready,
            audioPlan: AudioTrackPlanner.plan(metadata.audioTracks),
            subtitlePlan: SubtitlePlanner.plan(metadata.subtitleTracks)
        )
    }

    private func job(for file: MediaFile, tier: EncoderTier) -> TranscodeJob {
        TranscodeJob(
            input: file, outputURL: workDir.appendingPathComponent("out.mp4"),
            tier: tier, targetSizeMB: 20,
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
        return names.filter { $0 != "source.mkv" && $0 != "out.mp4" }
    }

    // MARK: - Tests

    func testFastTierProducesPlayableHDR10MP4() async throws {
        let file = try await makeHDR10Clip(seconds: 2)
        let session = TranscodeSession(encoder: VideoToolboxFFmpegEncoder(tempDirectory: workDir))
        let output = try await session.run(job: job(for: file, tier: .fast)) { _ in }

        try await assertPlayableHDRMP4(output)
        XCTAssertEqual(leftovers(), [], "intermediate files left behind")
    }

    func testPreciseTierProducesPlayableHDR10MP4AndCleansStats() async throws {
        let file = try await makeHDR10Clip(seconds: 2)
        let session = TranscodeSession(encoder: SoftwareEncoder(preset: .medium, tempDirectory: workDir))
        let output = try await session.run(job: job(for: file, tier: .precise)) { _ in }

        try await assertPlayableHDRMP4(output)
        XCTAssertEqual(leftovers(), [], "x265 stats / cutree / hevc left behind")
    }

    func testCancelLeavesNoOutputOrIntermediates() async throws {
        let file = try await makeHDR10Clip(seconds: 20)
        let session = TranscodeSession(encoder: SoftwareEncoder(preset: .medium, tempDirectory: workDir))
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
}
