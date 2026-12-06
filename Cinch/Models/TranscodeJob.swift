import Foundation

struct TranscodeJob: Identifiable, Hashable, Sendable {
    let id: UUID
    let input: MediaFile
    var outputURL: URL

    var tier: EncoderTier
    var targetSizeMB: Int
    var allowSoftwareFallback: Bool

    var audioPlan: [AudioTrackPlan]
    var subtitlePlan: SubtitlePlan

    var analysis: AnalysisResult?
    var state: RunState

    init(
        input: MediaFile,
        outputURL: URL,
        tier: EncoderTier = .fast,
        targetSizeMB: Int = 5000,
        allowSoftwareFallback: Bool = true,
        audioPlan: [AudioTrackPlan] = [],
        subtitlePlan: SubtitlePlan = .defaultPlan,
        analysis: AnalysisResult? = nil,
        state: RunState = .pending
    ) {
        self.id = UUID()
        self.input = input
        self.outputURL = outputURL
        self.tier = tier
        self.targetSizeMB = targetSizeMB
        self.allowSoftwareFallback = allowSoftwareFallback
        self.audioPlan = audioPlan
        self.subtitlePlan = subtitlePlan
        self.analysis = analysis
        self.state = state
    }

    enum RunState: Hashable, Sendable {
        case pending
        case analyzing
        case encoding(progress: Double)
        case completed
        case failed(TranscodeError)
    }
}

struct AnalysisResult: Hashable, Sendable {
    let colorProfile: ColorProfile
    let complexity: ComplexityCurve
}

struct AudioTrackPlan: Hashable, Sendable {
    let source: AudioTrack
    var include: Bool
    var action: Action

    enum Action: Hashable, Sendable {
        case passthrough
        case downmixDolbyStereo
        case downmixDolby51
        case transcodeAAC(bitrate: Int)
    }

    /// Estimated output bytes for this track at a given duration.
    func estimatedBytes(duration: TimeInterval) -> Int64 {
        guard include else { return 0 }
        let bitsPerSecond: Int
        switch AudioTrackPlanner.effectiveAction(for: self) {
        case .passthrough:
            bitsPerSecond = source.bitrate ?? Self.defaultBitrate(for: source)
        case .downmixDolbyStereo:
            bitsPerSecond = 192_000
        case .downmixDolby51:
            bitsPerSecond = 640_000
        case .transcodeAAC(let kbps):
            bitsPerSecond = kbps * 1000
        }
        return Int64(Double(bitsPerSecond) * duration / 8.0)
    }

    private static func defaultBitrate(for track: AudioTrack) -> Int {
        // Only reached when ffprobe has no bitrate (MKV without BPS tags).
        switch track.codec {
        case "flac", "alac":   return 700_000 * max(track.channels, 2)
        case "eac3":           return 768_000
        case "ac3":            return 640_000
        case "aac":            return 256_000
        default:               return 320_000
        }
    }
}

struct SubtitlePlan: Hashable, Sendable {
    var includeEmbedded: Bool
    var defaultLanguage: String?
    var externalSubtitle: ExternalSubtitle
    /// Burn an .ass/.ssa file with Cinch's default style instead of its own.
    /// Text formats (.srt …) always use the default style.
    var assUsesDefaultStyle: Bool = false

    static let defaultPlan = SubtitlePlan(
        includeEmbedded: true,
        defaultLanguage: nil,
        externalSubtitle: .none
    )

    enum ExternalSubtitle: Hashable, Sendable {
        case none
        case embedSoft(url: URL)
        case burnIn(url: URL)
    }

    /// Rough estimate: mov_text is tiny – 10 KB per minute per text track covers it.
    func estimatedBytes(duration: TimeInterval, textTrackCount: Int) -> Int64 {
        guard includeEmbedded else { return 0 }
        let minutes = max(duration / 60.0, 1)
        return Int64(minutes * Double(textTrackCount) * 10_000)
    }
}
