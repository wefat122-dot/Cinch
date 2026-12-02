import Foundation

/// Runs `ffmpeg` with streaming stderr access for progress parsing.
///
/// Call `run(arguments:onStderrChunk:)` with a closure that receives raw stderr chunks;
/// forward them to `FFmpegProgressParser` to get a `Double` 0–1 progress value.
enum FFmpegProcess {
    @discardableResult
    static func run(
        arguments: [String],
        ffmpegURL: URL? = nil,
        standardOutput: FileHandle = .nullDevice,
        onStderrChunk: (@Sendable (Data) -> Void)? = nil
    ) async throws -> Int32 {
        let url = try ffmpegURL ?? FFmpegBinary.ffmpeg()

        let process = Process()
        process.executableURL = url
        process.arguments = arguments

        let stderr = Pipe()
        process.standardError = stderr
        process.standardOutput = standardOutput

        let errorAccumulator = ErrorAccumulator()
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { await errorAccumulator.append(data) }
            onStderrChunk?(data)
        }

        let args = arguments
        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { proc in
                stderr.fileHandleForReading.readabilityHandler = nil
                let status = proc.terminationStatus
                if status == 0 {
                    continuation.resume(returning: status)
                } else {
                    Task {
                        let tail = await errorAccumulator.tail(bytes: 4096)
                        let logURL = FFmpegLogWriter.writeFailure(
                            arguments: args, stderrTail: tail, exitCode: status
                        )
                        continuation.resume(
                            throwing: TranscodeError.ffmpegFailed(
                                code: status, stderr: tail, logURL: logURL
                            )
                        )
                    }
                }
            }
            do {
                try process.run()
            } catch {
                stderr.fileHandleForReading.readabilityHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}

private actor ErrorAccumulator {
    private var buffer = Data()

    func append(_ data: Data) {
        buffer.append(data)
        if buffer.count > 16_384 {
            buffer = buffer.suffix(8_192)
        }
    }

    func tail(bytes: Int) -> String {
        let slice = buffer.suffix(bytes)
        return String(data: slice, encoding: .utf8) ?? ""
    }
}
