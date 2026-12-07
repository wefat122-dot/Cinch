import Foundation

/// Runs `primary`; if it fails for any reason other than cancellation or a too-small budget,
/// logs the error and re-encodes with `fallback` against the same budget.
struct FallbackEncoder: Encoder {
    static let totalPasses = 1

    let primary: any Encoder
    let fallback: any Encoder
    /// Receives the reason for a fallback; by default it goes to the Cinch log directory.
    var logNote: @Sendable (String) -> Void = { _ = FFmpegLogWriter.writeNote($0) }

    func encode(
        job: TranscodeJob,
        budget: EncodeBudget,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL {
        do {
            return try await primary.encode(job: job, budget: budget, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch TranscodeError.cancelled {
            throw TranscodeError.cancelled
        } catch let error as TranscodeError {
            if case .budgetTooSmall = error { throw error }
            return try await fallBack(after: error, job: job, budget: budget, progress: progress)
        } catch {
            return try await fallBack(after: error, job: job, budget: budget, progress: progress)
        }
    }

    private func fallBack(
        after error: Error,
        job: TranscodeJob,
        budget: EncodeBudget,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL {
        logNote("Primary encoder failed; falling back.\n\(job.input.url.lastPathComponent)\n\(error)")
        return try await fallback.encode(job: job, budget: budget, progress: progress)
    }
}
