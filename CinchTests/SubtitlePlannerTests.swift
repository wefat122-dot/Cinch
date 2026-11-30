import XCTest
@testable import Cinch

final class SubtitlePlannerTests: XCTestCase {
    private func sub(
        index: Int, codec: String, lang: String?, isDefault: Bool, graphical: Bool = false, forced: Bool = false
    ) -> SubtitleTrack {
        SubtitleTrack(
            index: index, codec: codec, language: lang,
            title: nil, isDefault: isDefault, isForced: forced, isGraphical: graphical
        )
    }

    func testGraphicalTracksAreDropped() {
        let tracks = [
            sub(index: 0, codec: "subrip", lang: "eng", isDefault: true),
            sub(index: 1, codec: "hdmv_pgs_subtitle", lang: "chi", isDefault: false, graphical: true),
        ]
        let plan = SubtitlePlanner.plan(tracks)
        XCTAssertTrue(plan.includeEmbedded)
        XCTAssertEqual(plan.defaultLanguage, "eng")
        XCTAssertEqual(SubtitlePlanner.includedTracks(from: tracks).count, 1)
    }

    func testFallsBackToEnglishWhenNoDefault() {
        let tracks = [
            sub(index: 0, codec: "subrip", lang: "chi", isDefault: false),
            sub(index: 1, codec: "ass",    lang: "eng", isDefault: false),
        ]
        let plan = SubtitlePlanner.plan(tracks)
        XCTAssertEqual(plan.defaultLanguage, "eng")
    }

    func testFallsBackToFirstWhenNoEnglishOrDefault() {
        let tracks = [
            sub(index: 0, codec: "subrip", lang: "jpn", isDefault: false),
            sub(index: 1, codec: "ass",    lang: "fre", isDefault: false),
        ]
        let plan = SubtitlePlanner.plan(tracks)
        XCTAssertEqual(plan.defaultLanguage, "jpn")
    }

    func testOnlyGraphicalTracksMeansExcluded() {
        let tracks = [
            sub(index: 0, codec: "hdmv_pgs_subtitle", lang: "eng", isDefault: true, graphical: true),
        ]
        let plan = SubtitlePlanner.plan(tracks)
        XCTAssertFalse(plan.includeEmbedded)
    }
}
