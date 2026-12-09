import XCTest
@testable import Cinch

final class SubtitleTextNormalizerTests: XCTestCase {
    private let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    private let srt = "1\n00:00:00,000 --> 00:00:01,000\n你好，世界\n"

    func testUTF8NeedsNoCopy() throws {
        XCTAssertNil(try SubtitleTextNormalizer.decodeIfNeeded(Data(srt.utf8)))
    }

    func testGBKIsDecoded() throws {
        let data = try XCTUnwrap(srt.data(using: gb18030))
        XCTAssertNil(String(data: data, encoding: .utf8), "fixture must not be valid UTF-8")
        XCTAssertEqual(try SubtitleTextNormalizer.decodeIfNeeded(data), srt)
    }

    func testUTF16WithBOMIsDecoded() throws {
        let data = try XCTUnwrap(srt.data(using: .utf16))   // includes BOM
        XCTAssertEqual(try SubtitleTextNormalizer.decodeIfNeeded(data), srt)
    }

    func testUTF8CopyIsWrittenForGBKFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cinch-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("字幕.srt")
        try XCTUnwrap(srt.data(using: gb18030)).write(to: source)

        let copy = try XCTUnwrap(try SubtitleTextNormalizer.utf8Copy(of: source))
        defer { try? FileManager.default.removeItem(at: copy) }
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), srt)
        XCTAssertEqual(copy.pathExtension, "srt")
    }
}

final class SizeCorrectionTests: XCTestCase {
    func testEncodeBudgetScalesCurveAndKeepsComplexity() {
        let curve = BitrateCurve(avgBitrate: 8_000_000,
                                 segments: [BitrateSegment(start: 0, end: 10, bitrate: 8_000_000)],
                                 vbvMaxrate: 16_000_000, vbvBufsize: 28_800_000)
        let b = EncodeBudget(curve: curve, complexity: .empty)
        XCTAssertEqual(b.videoBytes, 10_000_000)
        XCTAssertEqual(b.scaled(by: 0.5).videoBytes, 5_000_000)
        XCTAssertEqual(b.scaled(by: 0.5).complexity, .empty)
    }

    /// 1 MB of video over 20 s.
    private let curve = BitrateCurve(
        avgBitrate: 400_000,
        segments: [BitrateSegment(start: 0, end: 10, bitrate: 320_000),
                   BitrateSegment(start: 10, end: 20, bitrate: 480_000)],
        vbvMaxrate: 720_000, vbvBufsize: 1_440_000
    )

    func testWithinToleranceNeedsNoRetry() {
        XCTAssertNil(TranscodeSession.correctedCurve(
            curve, outputBytes: 1_004_000, videoBytes: 900_000, targetBytes: 1_000_000))
    }

    func testOvershootScalesVideoToFitWhatTracksLeave() throws {
        // 1.1 MB out, 1.0 MB of it video → tracks 100 KB; target 1 MB → video ≤ 885 KB.
        let fixed = try XCTUnwrap(TranscodeSession.correctedCurve(
            curve, outputBytes: 1_100_000, videoBytes: 1_000_000, targetBytes: 1_000_000))
        XCTAssertEqual(Double(fixed.avgBitrate), 400_000 * 0.885, accuracy: 1)
        XCTAssertEqual(Double(fixed.segments[1].bitrate), 480_000 * 0.885, accuracy: 1)
        XCTAssertLessThan(fixed.vbvMaxrate, curve.vbvMaxrate)
    }

    /// The encoder left 12 % of its budget unused, so scaling the budget by allowed / actual would
    /// still allow more than fits: the factor is relative to the budget.
    func testOvershootUnderUsedBudgetScalesFromBudget() throws {
        // 1.1 MB out, 880 KB video → tracks 220 KB; video ≤ 985 KB − 220 KB = 765 KB.
        let factor = try XCTUnwrap(TranscodeSession.correctionFactor(
            outputBytes: 1_100_000, videoBytes: 880_000, budgetBytes: 1_000_000, targetBytes: 1_000_000))
        XCTAssertEqual(factor * 1_000_000, 765_000, accuracy: 1)
    }

    /// Over budget: scaling the actual bytes is the tighter bound.
    func testOvershootOverBudgetScalesFromActual() throws {
        let factor = try XCTUnwrap(TranscodeSession.correctionFactor(
            outputBytes: 1_300_000, videoBytes: 1_200_000, budgetBytes: 1_000_000, targetBytes: 1_000_000))
        XCTAssertEqual(factor, 885_000.0 / 1_200_000, accuracy: 1e-9)
    }

    func testNoRetryWhenTracksAloneExceedTarget() {
        XCTAssertNil(TranscodeSession.correctedCurve(
            curve, outputBytes: 2_000_000, videoBytes: 500_000, targetBytes: 1_000_000))
    }

    func testBudgetUsesMeasuredTrackBytes() {
        let plan = AudioTrackPlan(
            source: AudioTrack(index: 0, codec: "flac", channels: 8, channelLayout: "7.1",
                               sampleRate: 48000, bitrate: nil, language: nil, title: nil,
                               isDefault: true, isCommentary: false, isAtmos: false),
            include: true, action: .passthrough)
        let estimated = BitrateBudget.compute(
            duration: 600, targetSizeMB: 1000, complexityCurve: .empty,
            audioPlan: [plan], subtitlePlan: .defaultPlan, textSubtitleCount: 0)
        let measured = BitrateBudget.compute(
            duration: 600, targetSizeMB: 1000, complexityCurve: .empty,
            audioPlan: [plan], subtitlePlan: .defaultPlan, textSubtitleCount: 0,
            measuredTrackBytes: 10_000_000)
        XCTAssertGreaterThan(measured.avgBitrate, estimated.avgBitrate)
    }

    func testZeroDurationDoesNotTrap() {
        let curve = BitrateBudget.compute(
            duration: 0, targetSizeMB: 1000, complexityCurve: .empty,
            audioPlan: [], subtitlePlan: .defaultPlan, textSubtitleCount: 0)
        XCTAssertEqual(curve.avgBitrate, 0)
    }
}

final class ScratchSweeperTests: XCTestCase {
    func testRemovesOnlyCinchLeftovers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)")
        let temp = root.appendingPathComponent("tmp")
        let caches = root.appendingPathComponent("caches")
        let subs = caches.appendingPathComponent("Cinch/subs")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["cinch-a.hevc", "cinch-a.stats.cutree", "other.txt"] {
            FileManager.default.createFile(atPath: temp.appendingPathComponent(name).path, contents: Data())
        }
        FileManager.default.createFile(atPath: subs.appendingPathComponent("x.srt").path, contents: Data())

        XCTAssertEqual(ScratchSweeper.sweep(tempDirectory: temp, cachesDirectory: caches,
                                            anotherInstanceRunning: false), 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temp.path), ["other.txt"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: subs.path), [])
    }

    /// A second Cinch (another copy, or the test host) must not delete the files of a job the
    /// first one is still running.
    func testLeavesFilesAloneWhileAnotherInstanceRuns() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)")
        let temp = root.appendingPathComponent("tmp")
        let subs = root.appendingPathComponent("caches/Cinch/subs")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        FileManager.default.createFile(atPath: temp.appendingPathComponent("cinch-a.hevc").path, contents: Data())
        FileManager.default.createFile(atPath: subs.appendingPathComponent("x.srt").path, contents: Data())

        XCTAssertEqual(ScratchSweeper.sweep(tempDirectory: temp,
                                            cachesDirectory: root.appendingPathComponent("caches"),
                                            anotherInstanceRunning: true), 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temp.path), ["cinch-a.hevc"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: subs.path), ["x.srt"])
    }

    func testDetectsOtherRunningProcesses() {
        // Finder always runs in a login session; this test host is the only Cinch.
        XCTAssertTrue(ScratchSweeper.anotherInstanceIsRunning(bundleIdentifier: "com.apple.finder"))
        XCTAssertFalse(ScratchSweeper.anotherInstanceIsRunning(bundleIdentifier: "com.wefat122.no-such-app"))
    }
}
