import Foundation

/// Runs `ffmpeg` with streaming stderr access for progress parsing.
///
/// Cancelling the calling task terminates the child process and throws
/// `TranscodeError.cancelled`.
enum FFmpegProcess {
    @discardableResult
    static func run(
        arguments: [String],
        ffmpegURL: URL? = nil,
        standardOutput: FileHandle = .nullDevice,
        onStderrChunk: (@Sendable (Data) -> Void)? = nil
    ) async throws -> Int32 {
        try Task.checkCancellation()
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
            errorAccumulator.append(data)
            onStderrChunk?(data)
        }

        let handle = ChildProcessHandle()
        let args = arguments
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { proc in
                    ProcessRegistry.shared.unregister(proc)
                    stderr.fileHandleForReading.readabilityHandler = nil
                    if let rest = try? stderr.fileHandleForReading.readToEnd(), !rest.isEmpty {
                        errorAccumulator.append(rest)
                        onStderrChunk?(rest)
                    }
                    let status = proc.terminationStatus
                    if handle.isCancelled {
                        continuation.resume(throwing: TranscodeError.cancelled)
                    } else if status == 0 {
                        continuation.resume(returning: status)
                    } else {
                        let tail = errorAccumulator.tail(bytes: 4096)
                        let logURL = FFmpegLogWriter.writeFailure(
                            arguments: args, stderrTail: tail, exitCode: status
                        )
                        continuation.resume(
                            throwing: TranscodeError.ffmpegFailed(code: status, stderr: tail, logURL: logURL)
                        )
                    }
                }
                do {
                    try process.run()
                    ProcessRegistry.shared.register(process)
                    if !handle.attach(process) { ChildProcessHandle.stop(process) }
                } catch {
                    stderr.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }
}

private final class ErrorAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ data: Data) {
        lock.withLock {
            buffer.append(data)
            if buffer.count > 16_384 {
                buffer = buffer.suffix(8_192)
            }
        }
    }

    func tail(bytes: Int) -> String {
        lock.withLock { String(decoding: buffer.suffix(bytes), as: UTF8.self) }
    }
}
