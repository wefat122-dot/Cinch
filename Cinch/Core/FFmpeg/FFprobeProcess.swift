import Foundation

/// Runs ffprobe and drains both pipes while it is working.
/// Cancelling the calling task terminates ffprobe and throws `TranscodeError.cancelled`.
enum FFprobeProcess {
    static func run(arguments: [String], ffprobeURL: URL? = nil) async throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = try ffprobeURL ?? FFmpegBinary.ffprobe()
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        // terminationHandler instead of waitUntilExit(): the latter depends on the waiting
        // thread's run loop and can block forever off the main thread.
        let (exitStatus, exitContinuation) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { proc in
            ProcessRegistry.shared.unregister(proc)
            exitContinuation.yield(proc.terminationStatus)
            exitContinuation.finish()
        }

        let handle = ChildProcessHandle()
        return try await withTaskCancellationHandler {
            try process.run()
            ProcessRegistry.shared.register(process)
            if !handle.attach(process) { ChildProcessHandle.stop(process) }

            async let output = read(stdout.fileHandleForReading)
            async let errors = read(stderr.fileHandleForReading)
            let (out, err) = try await (output, errors)
            var status: Int32 = -1
            for await value in exitStatus { status = value }

            if handle.isCancelled { throw TranscodeError.cancelled }
            guard status == 0 else {
                let message = String(decoding: err, as: UTF8.self)
                throw TranscodeError.probeFailed(message.isEmpty ? "ffprobe exited \(status)" : message)
            }
            return out
        } onCancel: {
            handle.cancel()
        }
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
}
