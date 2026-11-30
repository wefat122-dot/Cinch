import Foundation

enum TranscodeError: Error, Hashable, Sendable {
    case probeFailed(String)
    case ffmpegFailed(code: Int32, stderr: String)
    case vtInitFailed
    case unsupportedSource(String)
    case cancelled
    case unknown
}
