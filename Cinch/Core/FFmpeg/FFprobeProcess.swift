import Foundation

/// Runs `ffprobe` and returns its stdout. Used by `Probe` to collect stream/format JSON.
enum FFprobeProcess {
    static func run(arguments: [String], ffprobeURL: URL? = nil) async throws -> Data {
        let url = try ffprobeURL ?? FFmpegBinary.ffprobe()

        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = url
            process.arguments = arguments

            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            process.terminationHandler = { proc in
                let out = (try? stdout.fileHandleForReading.readToEnd()) ?? Data()
                if proc.terminationStatus == 0 {
                    continuation.resume(returning: out)
                } else {
                    let errData = (try? stderr.fileHandleForReading.readToEnd()) ?? Data()
                    let message = String(data: errData, encoding: .utf8) ?? "ffprobe exited \(proc.terminationStatus)"
                    continuation.resume(throwing: TranscodeError.probeFailed(message))
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
