import Foundation

/// Builds a default `SubtitlePlan` for a given source.
///
/// Rules (v1):
/// - keep all embedded text subtitles; graphical (PGS/VOBSUB/DVB) are dropped (MP4 can't carry them)
/// - pick the default-language track for autodisplay; if none is flagged "default",
///   prefer English, then any track
enum SubtitlePlanner {
    static func plan(_ tracks: [SubtitleTrack]) -> SubtitlePlan {
        let textTracks = tracks.filter { !$0.isGraphical }
        let defaultLang = textTracks.first(where: { $0.isDefault })?.language
            ?? textTracks.first(where: { $0.language == "eng" })?.language
            ?? textTracks.first?.language
        return SubtitlePlan(
            includeEmbedded: !textTracks.isEmpty,
            defaultLanguage: defaultLang,
            externalSubtitle: .none
        )
    }

    /// Tracks that will actually be written into the MP4 (text only).
    static func includedTracks(from tracks: [SubtitleTrack]) -> [SubtitleTrack] {
        tracks.filter { !$0.isGraphical }
    }
}
