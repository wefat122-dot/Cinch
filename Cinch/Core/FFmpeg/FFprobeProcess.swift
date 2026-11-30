import Foundation

/// Runs ffprobe and drains both pipes while it is working.
enum FFprobeProcess {
    static func run(arguments: [String], ffprobeURL: URL? = nil) async throws -> Data {
        let process = Process()
        process.executableURL = try ffprobeURL ?? FFmpegBinary.ffprobe()
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()

        async let output = read(stdout.fileHandleForReading)
        async let errors = read(stderr.fileHandleForReading)
        let (out, err) = try await (output, errors)
        let status = await exitStatus(of: process)
        guard status == 0 else {
            let message = String(decoding: err, as: UTF8.self)
            throw TranscodeError.probeFailed(message.isEmpty ? "ffprobe exited \(status)" : message)
        }
        return out
    }

    private static func read(_ handle: FileHandle) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try handle.readToEnd() ?? Data())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func exitStatus(of process: Process) async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus)
            }
        }
    }
}
