import Foundation

/// Parses ffmpeg stderr "frame=.. time=hh:mm:ss.cs" lines into a 0–1 progress value.
///
/// Give it `totalDuration` (seconds) up front; feed each stderr chunk via `append`;
/// read `fractionComplete` whenever UI wants to refresh.
final class FFmpegProgressParser: @unchecked Sendable {
    private let totalDuration: TimeInterval
    private let lock = NSLock()
    private var pending = ""
    private var latestSeconds: TimeInterval = 0

    init(totalDuration: TimeInterval) {
        self.totalDuration = max(totalDuration, 0.001)
    }

    func append(_ chunk: Data) {
        guard let text = String(data: chunk, encoding: .utf8) else { return }
        lock.lock(); defer { lock.unlock() }
        pending.append(text)
        // ffmpeg writes "\r"-delimited progress lines; normalize so splitting works.
        pending = pending.replacingOccurrences(of: "\r", with: "\n")
        var consumed: String.Index = pending.startIndex
        while let nl = pending.range(of: "\n", range: consumed..<pending.endIndex) {
            let line = pending[consumed..<nl.lowerBound]
            if let seconds = Self.parseTime(in: line) { latestSeconds = seconds }
            consumed = nl.upperBound
        }
        pending.removeSubrange(pending.startIndex..<consumed)
    }

    var fractionComplete: Double {
        lock.lock(); defer { lock.unlock() }
        return min(1.0, max(0.0, latestSeconds / totalDuration))
    }

    static func parseTime<S: StringProtocol>(in line: S) -> TimeInterval? {
        guard let range = line.range(of: "time=") else { return nil }
        let tail = line[range.upperBound...]
        let spec = tail.prefix { !$0.isWhitespace }
        return parseHMS(String(spec))
    }

    static func parseHMS(_ spec: String) -> TimeInterval? {
        if spec.lowercased().contains("n/a") { return nil }
        let parts = spec.split(separator: ":")
        guard parts.count == 3,
              let h = Double(parts[0]),
              let m = Double(parts[1]),
              let s = Double(parts[2]) else { return nil }
        return h * 3600 + m * 60 + s
    }
}
