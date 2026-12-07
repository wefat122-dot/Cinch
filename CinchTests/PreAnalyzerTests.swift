import XCTest
@testable import Cinch

final class PreAnalyzerTests: XCTestCase {
    func testParsesSignalstatsMetadataLog() {
        let log = """
        frame:0    pts:0        pts_time:0
        lavfi.signalstats.YDIF=12.5
        lavfi.scene_score=0.00
        frame:1    pts:24000    pts_time:1.000
        lavfi.signalstats.YDIF=24.0
        lavfi.scene_score=0.35
        frame:2    pts:48000    pts_time:2.000
        lavfi.signalstats.YDIF=6.0
        lavfi.scene_score=0.00
        """
        let curve = PreAnalyzer.parseMetadataLog(log, duration: 3)
        XCTAssertEqual(curve.samples.count, 3)
        XCTAssertEqual(curve.samples[0].timestamp, 0, accuracy: 0.001)
        XCTAssertEqual(curve.samples[1].timestamp, 1.0, accuracy: 0.001)
        XCTAssertEqual(curve.samples[2].timestamp, 2.0, accuracy: 0.001)
        XCTAssertEqual(curve.sceneChanges, [1.0])
        XCTAssertGreaterThan(curve.avgComplexity, 0)
        XCTAssertLessThanOrEqual(curve.peakComplexity, 1.0)
    }

    func testStaticTextureGetsMoreWeightWithoutMotion() {
        let log = """
        frame:0 pts_time:0
        lavfi.signalstats.YDIF=0
        lavfi.entropy.normalized_entropy.normal.Y=0.10
        frame:1 pts_time:1
        lavfi.signalstats.YDIF=0
        lavfi.entropy.normalized_entropy.normal.Y=0.75
        """
        let curve = PreAnalyzer.parseMetadataLog(log, duration: 2)
        XCTAssertEqual(curve.samples.count, 2)
        XCTAssertGreaterThan(curve.samples[1].complexity, curve.samples[0].complexity)
    }

    func testEmptyLogReturnsEmptyCurve() {
        let curve = PreAnalyzer.parseMetadataLog("", duration: 10)
        XCTAssertTrue(curve.samples.isEmpty)
        XCTAssertEqual(curve.avgComplexity, 0)
    }

    func testHandlesHighMotionClampedTo1() {
        let log = """
        frame:0    pts_time:0
        lavfi.signalstats.YDIF=500.0
        lavfi.scene_score=1.0
        """
        let curve = PreAnalyzer.parseMetadataLog(log, duration: 1)
        XCTAssertEqual(curve.samples.first?.complexity ?? -1, 1.0, accuracy: 0.001)
    }

    private func video(width: Int, height: Int, bitDepth: Int = 10) -> VideoStream {
        VideoStream(codec: "hevc", width: width, height: height, frameRate: 24, bitDepth: bitDepth,
                    pixelFormat: "yuv420p10le", colorPrimaries: nil, colorTransfer: nil,
                    colorSpace: nil, hdr10Metadata: nil)
    }

    func testHardwareScanArguments() {
        let args = PreAnalyzer.scanArguments(url: URL(fileURLWithPath: "/x.mkv"),
                                             video: video(width: 3840, height: 1608), hardware: true)
        XCTAssertEqual(Array(args.prefix(6)), ["-nostdin", "-hide_banner", "-hwaccel", "videotoolbox",
                                               "-hwaccel_output_format", "videotoolbox_vld"])
        let vf = args[args.firstIndex(of: "-vf")! + 1]
        XCTAssertTrue(vf.hasPrefix("setpts=PTS-STARTPTS,scale_vt=w=640:h=268,hwdownload,format=p010le,fps=4,format=yuv420p,scdet"))
    }

    func testHardwareScanUsesNV12For8Bit() {
        let args = PreAnalyzer.scanArguments(url: URL(fileURLWithPath: "/x.mkv"),
                                             video: video(width: 1920, height: 1080, bitDepth: 8), hardware: true)
        XCTAssertTrue(args[args.firstIndex(of: "-vf")! + 1].contains("scale_vt=w=640:h=360,hwdownload,format=nv12,"))
    }

    func testHardwareWithoutVideoFallsBackToSoftwareArguments() {
        let args = PreAnalyzer.scanArguments(url: URL(fileURLWithPath: "/x.mkv"), video: nil, hardware: true)
        XCTAssertFalse(args.contains("-hwaccel"))
    }

    func testSoftwareScanArgumentsUnchanged() {
        let args = PreAnalyzer.scanArguments(url: URL(fileURLWithPath: "/x.mkv"), video: nil, hardware: false)
        XCTAssertFalse(args.contains("-hwaccel"))
        XCTAssertTrue(args.contains("setpts=PTS-STARTPTS,fps=4,scale=640:-2,format=yuv420p,scdet,signalstats,entropy,metadata=mode=print:file=-"))
    }

    func testHardwareScanFindsCut() async throws {
        guard let ffmpeg = try? FFmpegBinary.ffmpeg() else { throw XCTSkip("embedded ffmpeg not available") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cinch-pa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appendingPathComponent("cut.mp4")
        try await FFmpegProcess.run(arguments: [
            "-nostdin", "-hide_banner", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24:duration=5",
            "-f", "lavfi", "-i", "smptebars=size=640x360:rate=24:duration=5",
            "-filter_complex", "[0:v][1:v]concat=n=2:v=1:a=0,format=yuv420p",
            "-c:v", "h264_videotoolbox", "-b:v", "8M", clip.path
        ], ffmpegURL: ffmpeg)
        let curve = try await PreAnalyzer.scan(
            url: clip, duration: 10,
            video: video(width: 640, height: 360, bitDepth: 8), ffmpegURL: ffmpeg
        )
        XCTAssertEqual(curve.samples.count, 10)
        XCTAssertEqual(curve.sceneChanges.filter { (4.75...5.25).contains($0) }.count, 1)
    }
}
