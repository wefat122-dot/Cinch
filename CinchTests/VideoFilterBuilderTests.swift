import XCTest
@testable import Cinch

final class VideoFilterBuilderTests: XCTestCase {
    func testNoFiltersReturnsNil() {
        XCTAssertNil(VideoFilterBuilder.filterChain(
            subtitlePlan: .defaultPlan, scaleFilter: nil
        ))
    }

    func testScaleOnlyReturnsScale() {
        let filter = VideoFilterBuilder.filterChain(
            subtitlePlan: .defaultPlan, scaleFilter: "scale=w=1920:h=1080"
        )
        XCTAssertEqual(filter, "scale=w=1920:h=1080")
    }

    func testBurnInOnlyReturnsSubtitlesFilter() {
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .burnIn(url: URL(fileURLWithPath: "/tmp/subs.srt"))
        let filter = VideoFilterBuilder.filterChain(subtitlePlan: plan, scaleFilter: nil)
        XCTAssertEqual(filter, "subtitles='/tmp/subs.srt'")
    }

    func testBurnInBeforeScale() {
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .burnIn(url: URL(fileURLWithPath: "/tmp/a.srt"))
        let filter = VideoFilterBuilder.filterChain(
            subtitlePlan: plan, scaleFilter: "scale=w=1920:h=1080"
        )
        XCTAssertEqual(filter, "subtitles='/tmp/a.srt',scale=w=1920:h=1080")
    }

    func testEscapesSingleQuote() {
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .burnIn(url: URL(fileURLWithPath: "/tmp/don't.srt"))
        let filter = VideoFilterBuilder.filterChain(subtitlePlan: plan, scaleFilter: nil)
        XCTAssertEqual(filter, "subtitles='/tmp/don'\\''t.srt'")
    }

    func testPathWithSpacesAndChineseCharsPassesThroughInsideQuotes() {
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .burnIn(url: URL(fileURLWithPath: "/tmp/复仇者 4.srt"))
        let filter = VideoFilterBuilder.filterChain(subtitlePlan: plan, scaleFilter: nil)
        XCTAssertEqual(filter, "subtitles='/tmp/复仇者 4.srt'")
    }

    func testSoftEmbedDoesNotProduceBurnIn() {
        var plan = SubtitlePlan.defaultPlan
        plan.externalSubtitle = .embedSoft(url: URL(fileURLWithPath: "/tmp/a.srt"))
        XCTAssertNil(VideoFilterBuilder.filterChain(subtitlePlan: plan, scaleFilter: nil))
    }
}
