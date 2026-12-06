import XCTest
@testable import Cinch

final class VideoFilterBuilderTests: XCTestCase {
    private func makeSubtitleFile(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cinch-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try "1\n00:00:00,000 --> 00:00:01,000\nhi\n".data(using: .utf8)!.write(to: url)
        return url
    }

    func testNoFiltersReturnsNil() {
        XCTAssertNil(VideoFilterBuilder.filterChain(
            subtitlePlan: .defaultPlan, scaleFilter: nil
        ))
    }

    func testScaleOnlyReturnsScale() {
        let chain = VideoFilterBuilder.filterChain(
            subtitlePlan: .defaultPlan, scaleFilter: "scale=w=1920:h=1080"
        )
        XCTAssertEqual(chain?.filter, "scale=w=1920:h=1080")
        XCTAssertEqual(chain?.tempFiles.count, 0)
    }

    func testBurnInSubtitleMirroredToASCIIPath() throws {
        let subtitle = try makeSubtitleFile("sub 1.srt")
        defer { try? FileManager.default.removeItem(at: subtitle.deletingLastPathComponent()) }
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .burnIn(url: subtitle)
        let chain = VideoFilterBuilder.filterChain(subtitlePlan: plan, scaleFilter: nil)
        let unwrapped = try XCTUnwrap(chain)
        XCTAssertTrue(unwrapped.filter.hasPrefix("subtitles=filename="))
        XCTAssertTrue(unwrapped.filter.contains(".srt"))
        XCTAssertFalse(unwrapped.filter.contains(subtitle.lastPathComponent))  // original name hidden
        XCTAssertEqual(unwrapped.tempFiles.count, 1)
        // The mirrored file must exist and be ASCII-only.
        let mirror = try XCTUnwrap(unwrapped.tempFiles.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mirror.path))
        XCTAssertTrue(mirror.lastPathComponent.allSatisfy { $0.isASCII })
        try FileManager.default.removeItem(at: mirror)
    }

    func testBurnInPixelFormatSuffixKeepsHDR10() throws {
        let subtitle = try makeSubtitleFile("a.srt")
        defer { try? FileManager.default.removeItem(at: subtitle.deletingLastPathComponent()) }
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .burnIn(url: subtitle)
        let chain = try XCTUnwrap(VideoFilterBuilder.filterChain(
            subtitlePlan: plan, scaleFilter: nil, pixelFormat: "yuv420p10le"
        ))
        XCTAssertTrue(chain.filter.hasSuffix("format=yuv420p10le"))
        for url in chain.tempFiles { try? FileManager.default.removeItem(at: url) }
    }

    func testScaleOnlyDoesNotAppendFormatBecauseItAlreadyChoosesPixelFormat() {
        let chain = VideoFilterBuilder.filterChain(
            subtitlePlan: .defaultPlan,
            scaleFilter: "scale=w=1920:h=1080",
            pixelFormat: "yuv420p10le"
        )
        XCTAssertEqual(chain?.filter, "scale=w=1920:h=1080,format=yuv420p10le")
    }

    func testBurnInTextSubtitleGetsDefaultStyle() throws {
        let subtitle = try makeSubtitleFile("a.srt")
        defer { try? FileManager.default.removeItem(at: subtitle.deletingLastPathComponent()) }
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .burnIn(url: subtitle)
        let chain = try XCTUnwrap(VideoFilterBuilder.filterChain(subtitlePlan: plan, scaleFilter: nil))
        XCTAssertTrue(chain.filter.contains(":force_style='ScaledBorderAndShadow=yes,"))
        XCTAssertTrue(chain.filter.contains(",FontName=Heiti SC,"))
        for url in chain.tempFiles { try? FileManager.default.removeItem(at: url) }
    }

    func testBurnInASSKeepsAuthorStyle() throws {
        let subtitle = try makeSubtitleFile("a.ass")
        defer { try? FileManager.default.removeItem(at: subtitle.deletingLastPathComponent()) }
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .burnIn(url: subtitle)
        let chain = try XCTUnwrap(VideoFilterBuilder.filterChain(subtitlePlan: plan, scaleFilter: nil))
        XCTAssertFalse(chain.filter.contains("force_style"))
        for url in chain.tempFiles { try? FileManager.default.removeItem(at: url) }
    }

    func testBurnInASSCanOptIntoDefaultStyle() throws {
        let subtitle = try makeSubtitleFile("a.ass")
        defer { try? FileManager.default.removeItem(at: subtitle.deletingLastPathComponent()) }
        try "[Script Info]\nPlayResX: 1920\nPlayResY: 1080\n".write(to: subtitle, atomically: true, encoding: .utf8)
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .burnIn(url: subtitle)
        plan.assUsesDefaultStyle = true
        let chain = try XCTUnwrap(VideoFilterBuilder.filterChain(subtitlePlan: plan, scaleFilter: nil))
        XCTAssertTrue(chain.filter.contains("FontName=Heiti SC"))
        XCTAssertTrue(chain.filter.contains("FontSize=54.00"))
        for url in chain.tempFiles { try? FileManager.default.removeItem(at: url) }
    }

    func testSoftEmbedDoesNotProduceBurnIn() {
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .embedSoft(url: URL(fileURLWithPath: "/tmp/a.srt"))
        XCTAssertNil(VideoFilterBuilder.filterChain(subtitlePlan: plan, scaleFilter: nil))
    }

    func testEscapeFunctionHandlesSingleQuote() {
        XCTAssertEqual(VideoFilterBuilder.escape("don't"), "'don'\\''t'")
        XCTAssertEqual(VideoFilterBuilder.escape("a\\b"), "'a\\\\b'")
    }
}
