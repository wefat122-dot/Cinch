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
}

struct Chapter: Hashable, Sendable {
    let start: TimeInterval
    let end: TimeInterval
    let title: String?
}
