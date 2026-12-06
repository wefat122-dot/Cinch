import Foundation

struct AudioTrack: Hashable, Sendable {
    let index: Int
    let codec: String
    let channels: Int
    let channelLayout: String
    let sampleRate: Int
    let bitrate: Int?
    let language: String?
    let title: String?
    let isDefault: Bool
    let isCommentary: Bool
    let isAtmos: Bool
    /// ffprobe `profile`, e.g. "DTS-HD MA".
    var profile: String? = nil
}
