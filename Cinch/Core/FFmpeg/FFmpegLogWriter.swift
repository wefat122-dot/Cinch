import Foundation

/// Persists ffmpeg failures to `~/Library/Logs/Cinch/` so the UI can link to a
/// readable log even after the error is dismissed.
enum FFmpegLogWriter {
    static func directory() -> URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("Logs/Cinch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Writes command + stderr tail to a timestamped file. Returns the log URL.
    static func writeFailure(
        arguments: [String],
        stderrTail: String,
        exitCode: Int32
    ) -> URL? {
        let dir = directory()
        let timestamp = Self.filenameTimestamp()
        let url = dir.appendingPathComponent("ffmpeg-\(timestamp).log")

        let joined = arguments.map { arg in
            arg.contains(" ") ? "\"\(arg)\"" : arg
        }.joined(separator: " ")

        let body = """
        exit_code=\(exitCode)
        timestamp=\(ISO8601DateFormatter().string(from: Date()))

        # command
        ffmpeg \(joined)

        # stderr tail
        \(stderrTail)
        """

        do {
            try body.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    /// Writes a free-form note (e.g. an encoder fallback reason) next to the ffmpeg logs.
    @discardableResult
    static func writeNote(_ text: String) -> URL? {
        let url = directory().appendingPathComponent("note-\(filenameTimestamp()).log")
        let body = "timestamp=\(ISO8601DateFormatter().string(from: Date()))\n\n\(text)\n"
        do {
            try body.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    private static func filenameTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: Date())
    }
}
