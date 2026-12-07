import Foundation

/// Parses ffmpeg stderr "frame=.. fps=.. time=hh:mm:ss.cs" lines.
///
/// Call `append(_:)` with each stderr chunk, then read the latest snapshot
/// (fractionComplete / fps / timeCode) whenever UI wants to refresh.
final class FFmpegProgressParser: @unchecked Sendable {
    private let totalDuration: TimeInterval
    private let lock = NSLock()
    private var pending = ""
    private var latestSeconds: TimeInterval = 0
    private var latestFPS: Double?
    private var latestTimeCode: String?

    init(totalDuration: TimeInterval) {
        self.totalDuration = max(totalDuration, 0.001)
    }

    func append(_ chunk: Data) {
        guard let text = String(data: chunk, encoding: .utf8) else { return }
        lock.lock(); defer { lock.unlock() }
        pending.append(text)
        pending = pending.replacingOccurrences(of: "\r", with: "\n")
        var consumed: String.Index = pending.startIndex
        while let nl = pending.range(of: "\n", range: consumed..<pending.endIndex) {
            let line = pending[consumed..<nl.lowerBound]
            ingest(line)
            consumed = nl.upperBound
        }
        pending.removeSubrange(pending.startIndex..<consumed)
    }

    private func ingest<S: StringProtocol>(_ line: S) {
        if let spec = Self.capture(after: "time=", in: line), let seconds = Self.parseHMS(spec) {
            latestSeconds = seconds
            latestTimeCode = Self.formatTime(seconds)
        }
        if let spec = Self.capture(after: "fps=", in: line), let fps = Double(spec), fps > 0 {
            latestFPS = fps
        }
    }

    var fractionComplete: Double {
        lock.lock(); defer { lock.unlock() }
        return min(1.0, max(0.0, latestSeconds / totalDuration))
    }

    var fps: Double? {
        lock.lock(); defer { lock.unlock() }
        return latestFPS
    }

    /// Output time of the last progress line; nil before the first.
    var seconds: TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        return latestTimeCode == nil ? nil : latestSeconds
    }

    var timeCode: String? {
        lock.lock(); defer { lock.unlock() }
        return latestTimeCode
    }

    static func capture<S: StringProtocol>(after key: String, in line: S) -> String? {
        guard let range = line.range(of: key) else { return nil }
        // ffmpeg right-aligns numeric fields with leading spaces, e.g. `fps= 25` / `frame=  142`.
        // Skip those so we read the value, not the padding.
        let tail = line[range.upperBound...].drop(while: { $0 == " " || $0 == "\t" })
        let spec = tail.prefix { !$0.isWhitespace }
        return spec.isEmpty ? nil : String(spec)
    }

    static func parseTime<S: StringProtocol>(in line: S) -> TimeInterval? {
        guard let spec = capture(after: "time=", in: line) else { return nil }
        return parseHMS(spec)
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

    static func formatTime(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }
}
