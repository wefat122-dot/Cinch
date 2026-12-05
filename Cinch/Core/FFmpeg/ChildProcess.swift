import Foundation

/// Tracks every ffmpeg/ffprobe child so cancellation and app quit can stop them.
final class ProcessRegistry: @unchecked Sendable {
    static let shared = ProcessRegistry()

    private let lock = NSLock()
    private var running: [ObjectIdentifier: Process] = [:]

    func register(_ process: Process) {
        lock.withLock { running[ObjectIdentifier(process)] = process }
    }

    func unregister(_ process: Process) {
        lock.withLock { running[ObjectIdentifier(process)] = nil }
    }

    var hasRunning: Bool {
        lock.withLock { running.values.contains { $0.isRunning } }
    }

    /// Called on app quit: no time for a graceful shutdown.
    func killAll() {
        let processes = lock.withLock { Array(running.values) }
        for process in processes where process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }
}

/// Cancellation-safe handle around a `Process` that may not have launched yet.
///
/// `cancel()` can arrive before, during or after `Process.run()`; terminating a process
/// that hasn't launched raises an Objective-C exception, so the launch side calls
/// `attach` and learns whether it should stop immediately.
final class ChildProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private(set) var isCancelled = false

    /// Returns false if cancellation already happened; the caller must stop the process.
    func attach(_ process: Process) -> Bool {
        lock.withLock {
            self.process = process
            return !isCancelled
        }
    }

    func cancel() {
        let target: Process? = lock.withLock {
            isCancelled = true
            return process
        }
        if let target { Self.stop(target) }
    }

    /// SIGTERM lets ffmpeg close its output cleanly; SIGKILL if it hasn't exited in 3 s.
    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}
