import Foundation

/// Locates the embedded `ffmpeg` / `ffprobe` binaries shipped inside the app bundle.
///
/// Dev fallback: when running tests or a hollow Debug build without the binaries copied
/// into Resources yet, we look in `$CINCH_FFMPEG_DIR` (set via a scheme env var) or on PATH.
enum FFmpegBinary {
    /// Thrown when the required binary cannot be located on disk.
    struct NotFound: Error, CustomStringConvertible {
        let tool: String
        var description: String { "\(tool) binary not found in bundle, $CINCH_FFMPEG_DIR, or PATH." }
    }

    static func ffmpeg() throws -> URL { try locate("ffmpeg") }
    static func ffprobe() throws -> URL { try locate("ffprobe") }

    private static func locate(_ tool: String) throws -> URL {
        if let url = Bundle.main.url(forResource: tool, withExtension: nil),
           FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }

        if let dir = ProcessInfo.processInfo.environment["CINCH_FFMPEG_DIR"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(tool)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }

        for pathEntry in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let url = URL(fileURLWithPath: String(pathEntry)).appendingPathComponent(tool)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }

        throw NotFound(tool: tool)
    }
}
