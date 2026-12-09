import Foundation

struct MediaMetadata: Hashable, Sendable {
    let duration: TimeInterval
    let fileSize: Int64
    let container: String
    let video: VideoStream
    let audioTracks: [AudioTrack]
    let subtitleTracks: [SubtitleTrack]
    let chapters: [Chapter]
}

struct VideoStream: Hashable, Sendable {
    let codec: String
    let width: Int
    let height: Int
    let frameRate: Double
    let bitDepth: Int
    let pixelFormat: String
    let colorPrimaries: String?
    let colorTransfer: String?
    let colorSpace: String?
    let hdr10Metadata: HDR10Metadata?
    /// Seconds from the file's start (its earliest stream) to the video's first frame; 0 when the
    /// video starts the file. ffmpeg measures input timestamps, and `-ss`, from the file's start.
    var leadIn: TimeInterval = 0
}

struct Chapter: Hashable, Sendable {
    let start: TimeInterval
    let end: TimeInterval
    let title: String?
}
