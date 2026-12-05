import XCTest
@testable import Cinch

@MainActor
final class MainViewModelTests: XCTestCase {
    private var outputs: [URL] = []

    override func tearDown() async throws {
        outputs.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    private func readyFile(_ name: String) -> MediaFile {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cinch-vm-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        outputs.append(dir)
        let metadata = MediaMetadata(
            duration: 60, fileSize: 1_000_000, container: "matroska",
            video: VideoStream(
                codec: "hevc", width: 1920, height: 1080, frameRate: 24, bitDepth: 8,
                pixelFormat: "yuv420p", colorPrimaries: nil, colorTransfer: nil, colorSpace: nil,
                hdr10Metadata: nil
            ),
            audioTracks: [], subtitleTracks: [], chapters: []
        )
        return MediaFile(url: dir.appendingPathComponent("\(name).mkv"), metadata: metadata, state: .ready)
    }

    /// Encoder delays are cancellable sleeps, so `stop()` interrupts them like a real ffmpeg run.
    private func model(encodeDelay: TimeInterval) -> MainViewModel {
        MainViewModel(
            makeSession: { _ in
                TranscodeSession(encoder: DelayEncoder(delay: encodeDelay), muxer: TouchMuxer(), scanner: EmptyScanner())
            },
            notifier: nil
        )
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out"); return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testRemovingQueuedFileDuringRunDoesNotCrashAndSkipsIt() async throws {
        let vm = model(encodeDelay: 0.3)
        vm.files = [readyFile("a"), readyFile("b"), readyFile("c")]
        let removedID = vm.files[2].id

        vm.start()
        try await waitUntil { vm.currentFileID == vm.files.first?.id }
        vm.remove(id: removedID)

        try await waitUntil { vm.phase == .idle }
        XCTAssertEqual(vm.files.count, 2)
        XCTAssertTrue(vm.files.allSatisfy(\.isCompleted))
    }

    func testRemovingTheRunningFileIsIgnored() async throws {
        let vm = model(encodeDelay: 0.3)
        vm.files = [readyFile("a")]
        let id = vm.files[0].id

        vm.start()
        try await waitUntil { vm.currentFileID == id }
        vm.remove(id: id)
        XCTAssertEqual(vm.files.count, 1)

        try await waitUntil { vm.phase == .idle }
        XCTAssertTrue(vm.files[0].isCompleted)
    }

    func testStopCancelsCurrentFileAndLeavesQueueReady() async throws {
        let vm = model(encodeDelay: 30)
        vm.files = [readyFile("a"), readyFile("b")]

        vm.start()
        try await waitUntil { vm.currentFileID == vm.files[0].id }
        vm.stop()
        XCTAssertEqual(vm.phase, .stopping)

        try await waitUntil { vm.phase == .idle }
        XCTAssertEqual(vm.files[0].state, .failed(.cancelled))
        XCTAssertEqual(vm.files[1].state, .ready)
        XCTAssertNil(vm.currentFileID)
        XCTAssertTrue(vm.canStart)
    }

    func testStartWhileRunningIsIgnoredSoThereIsNeverASecondLoop() async throws {
        let vm = model(encodeDelay: 0.2)
        vm.files = [readyFile("a"), readyFile("b")]
        vm.start()
        vm.start()
        try await waitUntil { vm.phase == .idle }
        XCTAssertTrue(vm.files.allSatisfy(\.isCompleted))
    }

    func testFilesAddedDuringRunAreProcessed() async throws {
        let vm = model(encodeDelay: 0.2)
        vm.files = [readyFile("a")]
        vm.start()
        try await waitUntil { vm.currentFileID != nil }
        vm.files.append(readyFile("late"))

        try await waitUntil { vm.phase == .idle }
        XCTAssertEqual(vm.files.filter(\.isCompleted).count, 2)
    }

    func testRetryPutsCancelledFileBackInQueue() async throws {
        let vm = model(encodeDelay: 0)
        var file = readyFile("a")
        file.state = .failed(.cancelled)
        vm.files = [file]
        XCTAssertFalse(vm.canStart)
        vm.retry(id: file.id)
        XCTAssertTrue(vm.canStart)
    }

    func testAddingSameFileTwiceIsIgnored() {
        let vm = model(encodeDelay: 0)
        let file = readyFile("a")
        vm.files = [file]
        vm.addFiles([file.url])
        XCTAssertEqual(vm.files.count, 1)
    }

    func testTargetSizeUsesDecimalGigabytes() {
        let vm = model(encodeDelay: 0)
        vm.targetSizeGB = 5
        // 5 GB as Finder shows it is ~4768 MiB.
        XCTAssertEqual(vm.targetSizeMB, 4768)
    }
}

private struct DelayEncoder: Encoder {
    static let totalPasses = 1
    let delay: TimeInterval

    func encode(
        job: TranscodeJob,
        curve: BitrateCurve,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL {
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        return FileManager.default.temporaryDirectory.appendingPathComponent("cinch-vm-\(job.id).hevc")
    }
}

private struct TouchMuxer: MuxerInvoking {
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

private struct EmptyScanner: ComplexityScanning {
    func scan(
        url: URL, duration: TimeInterval,
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws -> ComplexityCurve { .empty }
}
