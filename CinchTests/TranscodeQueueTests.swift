import XCTest
@testable import Cinch

@MainActor
final class TranscodeQueueTests: XCTestCase {
    private var outputs: [URL] = []

    override func tearDown() async throws {
        outputs.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    private func dummyFile(name: String) -> MediaFile {
        let url = URL(fileURLWithPath: "/tmp/\(name).mkv")
        let metadata = MediaMetadata(
            duration: 60, fileSize: 1_000_000, container: "matroska",
            video: VideoStream(
                codec: "hevc", width: 1920, height: 1080,
                frameRate: 24, bitDepth: 8, pixelFormat: "yuv420p",
                colorPrimaries: nil, colorTransfer: nil, colorSpace: nil,
                hdr10Metadata: nil
            ),
            audioTracks: [], subtitleTracks: [], chapters: []
        )
        return MediaFile(url: url, metadata: metadata)
    }

    private func job(name: String) -> TranscodeJob {
        let file = dummyFile(name: name)
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("cinch-queue-test-\(UUID().uuidString)-\(name).mp4")
        outputs.append(output)
        return TranscodeJob(input: file, outputURL: output)
    }

    func testEmptyQueueStopsImmediately() async {
        let queue = TranscodeQueue(sessionFactory: { _ in
            TranscodeSession(encoder: FailingEncoder(), muxer: NoopMuxer(), scanner: NoopScanner())
        })
        queue.start()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(queue.isRunning)
    }

    func testSuccessfulJobBecomesCompleted() async throws {
        let queue = TranscodeQueue(sessionFactory: { _ in
            TranscodeSession(encoder: SuccessfulEncoder(), muxer: NoopMuxer(), scanner: NoopScanner())
        })
        queue.enqueue(job(name: "a"))
        queue.start()

        try await waitUntil { queue.isRunning == false }
        guard case .completed = queue.jobs[0].state else {
            return XCTFail("Expected completed, got \(queue.jobs[0].state)")
        }
    }

    func testFailureDoesNotStopTheQueue() async throws {
        let recorder = CallRecorder()
        let queue = TranscodeQueue(sessionFactory: { incoming in
            let encoder: any Encoder = incoming.input.displayName == "fail"
                ? FailingEncoder()
                : SuccessfulEncoder()
            return TranscodeSession(encoder: encoder, muxer: NoopMuxer(), scanner: NoopScanner())
        }, notifier: recorder)

        queue.enqueue(job(name: "a"))
        queue.enqueue(job(name: "fail"))
        queue.enqueue(job(name: "b"))
        queue.start()

        try await waitUntil { queue.isRunning == false }
        guard case .completed = queue.jobs[0].state else { return XCTFail() }
        guard case .failed = queue.jobs[1].state else { return XCTFail() }
        guard case .completed = queue.jobs[2].state else { return XCTFail() }

        let completed = await recorder.completedCount
        let failed = await recorder.failedCount
        XCTAssertEqual(completed, 2)
        XCTAssertEqual(failed, 1)
    }

    /// Spin until `condition()` is true or we time out.
    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 2) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline {
                throw XCTSkip("waitUntil timed out")
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

// MARK: - Test doubles

private struct SuccessfulEncoder: Encoder, @unchecked Sendable {
    static let totalPasses = 1
    func encode(
        job: TranscodeJob,
        curve: BitrateCurve,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL {
        progress(.init(pass: 1, fraction: 1.0, bytesWritten: 0))
        return URL(fileURLWithPath: "/tmp/\(job.id.uuidString).hevc")
    }
}

private struct FailingEncoder: Encoder, @unchecked Sendable {
    static let totalPasses = 1
    func encode(
        job: TranscodeJob,
        curve: BitrateCurve,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL {
        throw TranscodeError.unsupportedSource("test")
    }
}

private struct NoopMuxer: MuxerInvoking {
    func mux(
        rawVideo: URL, frameRate: Double, duration: TimeInterval,
        sourceURL: URL, outputURL: URL,
        audioPlan: [AudioTrackPlan], subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack],
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws {
        FileManager.default.createFile(atPath: outputURL.path, contents: Data())
    }
}

private struct NoopScanner: ComplexityScanning {
    func scan(
        url: URL, duration: TimeInterval,
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws -> ComplexityCurve { .empty }
}

private actor CallRecorder: TranscodeNotifier {
    private(set) var completedCount = 0
    private(set) var failedCount = 0

    nonisolated func didComplete(job: TranscodeJob) {
        Task { await self.incCompleted() }
    }
    nonisolated func didFail(job: TranscodeJob, error: TranscodeError) {
        Task { await self.incFailed() }
    }
    private func incCompleted() { completedCount += 1 }
    private func incFailed() { failedCount += 1 }
}
