import Foundation

struct SubtitleTrack: Hashable, Sendable {
    let index: Int
    let codec: String
    let language: String?
    let title: String?
    let isDefault: Bool
    let isForced: Bool
    let isGraphical: Bool
}
