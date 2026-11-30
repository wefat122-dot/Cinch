import Foundation

struct MediaFile: Identifiable, Hashable, Sendable {
    let id: UUID
    let url: URL
    let displayName: String
    var metadata: MediaMetadata?
    var state: State

    // Per-file transcode plans, populated from defaults after probe; UI can edit.
    var resolution: OutputResolution = .original
    var audioPlan: [AudioTrackPlan]
    var subtitlePlan: SubtitlePlan

    init(
        url: URL,
        metadata: MediaMetadata? = nil,
        state: State = .pending,
        audioPlan: [AudioTrackPlan] = [],
        subtitlePlan: SubtitlePlan = .defaultPlan
    ) {
        self.id = UUID()
        self.url = url
        self.displayName = url.deletingPathExtension().lastPathComponent
        self.metadata = metadata
        self.state = state
        self.audioPlan = audioPlan
        self.subtitlePlan = subtitlePlan
    }

    enum State: Hashable, Sendable {
        case pending
        case analyzing
        case ready
        case queued
        case running(TranscodeProgress)
        case completed(output: URL)
        case failed(TranscodeError)
        case skipped
    }
}

enum OutputResolution: Int, CaseIterable, Hashable, Sendable {
    case original = 0
    case hd = 720
    case fullHD = 1080
    case quadHD = 1440
    case ultraHD = 2160

    var label: String { self == .original ? "原始分辨率" : "\(rawValue)p" }

    func scaleFilter(for video: VideoStream?) -> String? {
        guard self != .original, let video else { return nil }
        let longEdge = rawValue * 16 / 9
        let width = video.width >= video.height ? longEdge : rawValue
        let height = video.width >= video.height ? rawValue : longEdge
        guard video.width > width || video.height > height else { return nil }
        return "scale=w=\(width):h=\(height):force_original_aspect_ratio=decrease:force_divisible_by=2"
    }
}
