import XCTest
@testable import Cinch

final class FallbackEncoderTests: XCTestCase {
    private final class StubEncoder: Encoder, @unchecked Sendable {
        static let totalPasses = 1
        private let lock = NSLock()
        private var _calls = 0
        private var _budgets: [EncodeBudget] = []
        let result: Result<URL, Error>
        var calls: Int { lock.withLock { _calls } }
        var budgets: [EncodeBudget] { lock.withLock { _budgets } }
        init(_ result: Result<URL, Error>) { self.result = result }

        func encode(job: TranscodeJob, budget: EncodeBudget,
                    progress: @Sendable @escaping (EncodeProgress) -> Void) async throws -> URL {
            lock.withLock { _calls += 1; _budgets.append(budget) }
            return try result.get()
        }
    }

    private let budget: EncodeBudget = {
        let curve = BitrateCurve(
            avgBitrate: 1_000_000,
            segments: [BitrateSegment(start: 0, end: 10, bitrate: 1_000_000)],
            vbvMaxrate: 2_000_000, vbvBufsize: 2_000_000
        )
        let complexity = ComplexityCurve(samples: [], sceneChanges: [], avgComplexity: 0.5, peakComplexity: 0.5)
        return EncodeBudget(curve: curve, complexity: complexity)
    }()

    private func makeJob() -> TranscodeJob {
        let video = VideoStream(
            codec: "hevc", width: 640, height: 360, frameRate: 24, bitDepth: 10,
            pixelFormat: "yuv420p10le", colorPrimaries: nil, colorTransfer: nil,
            colorSpace: nil, hdr10Metadata: nil
        )
        let metadata = MediaMetadata(
            duration: 10, fileSize: 1 << 30, container: "matroska", video: video,
            audioTracks: [], subtitleTracks: [], chapters: []
        )
        let file = MediaFile(url: URL(fileURLWithPath: "/in.mkv"), metadata: metadata, state: .ready)
        return TranscodeJob(input: file, outputURL: URL(fileURLWithPath: "/tmp/out.mp4"), targetSizeMB: 5)
    }

    private final class NoteSink: @unchecked Sendable {
        private let lock = NSLock()
        private var _notes: [String] = []
        var notes: [String] { lock.withLock { _notes } }
        func record(_ note: String) { lock.withLock { _notes.append(note) } }
    }

    private let sink = NoteSink()

    private func run(primary: StubEncoder, fallback: StubEncoder) async throws -> URL {
        let sink = self.sink
        return try await FallbackEncoder(primary: primary, fallback: fallback, logNote: { sink.record($0) })
            .encode(job: makeJob(), budget: budget) { _ in }
    }

    func testFallsBackOnFFmpegFailure() async throws {
        let primary = StubEncoder(.failure(TranscodeError.ffmpegFailed(code: 1, stderr: "boom", logURL: nil)))
        let fallbackURL = URL(fileURLWithPath: "/tmp/fallback.hevc")
        let fallback = StubEncoder(.success(fallbackURL))
        let url = try await run(primary: primary, fallback: fallback)
        XCTAssertEqual(url, fallbackURL)
        XCTAssertEqual(primary.calls, 1)
        XCTAssertEqual(fallback.calls, 1)
        XCTAssertEqual(fallback.budgets, [budget], "fallback must get the same budget")
        XCTAssertEqual(sink.notes.count, 1)
        XCTAssertTrue(sink.notes[0].contains("boom"), "note must carry the primary error")
    }

    func testReturnsPrimaryResultWithoutFallback() async throws {
        let primaryURL = URL(fileURLWithPath: "/tmp/primary.hevc")
        let primary = StubEncoder(.success(primaryURL))
        let fallback = StubEncoder(.success(URL(fileURLWithPath: "/tmp/fallback.hevc")))
        let url = try await run(primary: primary, fallback: fallback)
        XCTAssertEqual(url, primaryURL)
        XCTAssertEqual(fallback.calls, 0)
        XCTAssertEqual(sink.notes, [])
    }

    func testDoesNotFallBackOnCancel() async {
        let primary = StubEncoder(.failure(TranscodeError.cancelled))
        let fallback = StubEncoder(.success(URL(fileURLWithPath: "/tmp/fallback.hevc")))
        do {
            _ = try await run(primary: primary, fallback: fallback)
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? TranscodeError, .cancelled)
        }
        XCTAssertEqual(fallback.calls, 0)
        XCTAssertEqual(sink.notes, [])
    }

    func testDoesNotFallBackOnCancellationError() async {
        let primary = StubEncoder(.failure(CancellationError()))
        let fallback = StubEncoder(.success(URL(fileURLWithPath: "/tmp/fallback.hevc")))
        do {
            _ = try await run(primary: primary, fallback: fallback)
            XCTFail("expected throw")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(fallback.calls, 0)
    }

    func testDoesNotFallBackOnBudgetTooSmall() async {
        let primary = StubEncoder(.failure(TranscodeError.budgetTooSmall(minimumMB: 42)))
        let fallback = StubEncoder(.success(URL(fileURLWithPath: "/tmp/fallback.hevc")))
        do {
            _ = try await run(primary: primary, fallback: fallback)
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? TranscodeError, .budgetTooSmall(minimumMB: 42))
        }
        XCTAssertEqual(fallback.calls, 0)
    }
}
