import Foundation

enum TranscodeError: Error, Hashable, Sendable {
    case probeFailed(String)
    case ffmpegFailed(code: Int32, stderr: String, logURL: URL?)
    case vtInitFailed
    case unsupportedSource(String)
    /// The budget can't hold the video even at the lowest quality level.
    case budgetTooSmall(minimumMB: Int)
    case cancelled
    case unknown

    /// First meaningful line of ffmpeg stderr, or a short fallback.
    var detailLine: String? {
        switch self {
        case .ffmpegFailed(_, let stderr, _):
            let lines = stderr.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            return lines.reversed().first { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return !t.isEmpty && !t.hasPrefix("frame=") && !t.hasPrefix("[info]")
            }.map(String.init)
        default:
            return nil
        }
    }

    var logURL: URL? {
        if case .ffmpegFailed(_, _, let url) = self { return url }
        return nil
    }
}
