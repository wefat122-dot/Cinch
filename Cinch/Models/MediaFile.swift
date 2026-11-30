import Foundation

struct MediaFile: Identifiable, Hashable, Sendable {
    let id: UUID
    let url: URL
    let displayName: String
    var metadata: MediaMetadata?
    var state: State

    init(url: URL, metadata: MediaMetadata? = nil, state: State = .pending) {
        self.id = UUID()
        self.url = url
        self.displayName = url.deletingPathExtension().lastPathComponent
        self.metadata = metadata
        self.state = state
    }

    enum State: Hashable, Sendable {
        case pending
        case analyzing
        case ready
        case queued
        case encoding(progress: Double)
        case completed(output: URL)
        case failed(TranscodeError)
        case skipped
    }
}
