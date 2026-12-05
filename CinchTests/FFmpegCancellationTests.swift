import XCTest
@testable import Cinch

/// Drives the embedded ffmpeg for real; skipped when the binary isn't bundled.
final class FFmpegCancellationTests: XCTestCase {
    private func requireFFmpeg() throws -> URL {
        do { return try FFmpegBinary.ffmpeg() }
        catch { throw XCTSkip("embedded ffmpeg not available") }
    }

    func testCancellingTaskStopsFFmpegAndThrowsCancelled() async throws {
        let ffmpeg = try requireFFmpeg()
        // `-re` paces input in real time, so this would run for 10 minutes if not stopped.
        let args = ["-hide_banner", "-re", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=24",
                    "-t", "600", "-f", "null", "-"]
        let task = Task {
            try await FFmpegProcess.run(arguments: args, ffmpegURL: ffmpeg)
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(ProcessRegistry.shared.hasRunning)

        let started = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch let error as TranscodeError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertFalse(ProcessRegistry.shared.hasRunning)
    }

    func testAlreadyCancelledTaskNeverLaunches() async throws {
        let ffmpeg = try requireFFmpeg()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await FFmpegProcess.run(arguments: ["-version"], ffmpegURL: ffmpeg)
        }
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as? TranscodeError) == .cancelled)
        }
    }

    func testNonZeroExitStillReportsFFmpegFailure() async throws {
        let ffmpeg = try requireFFmpeg()
        do {
            try await FFmpegProcess.run(arguments: ["-hide_banner", "-i", "/nonexistent/cinch.mkv"], ffmpegURL: ffmpeg)
            XCTFail("expected failure")
        } catch let TranscodeError.ffmpegFailed(code, stderr, _) {
            XCTAssertNotEqual(code, 0)
            XCTAssertTrue(stderr.contains("No such file"))
        }
    }
}
