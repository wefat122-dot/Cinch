import Foundation
import Observation

/// Serial job queue: picks the next pending job, runs it, marks completed/failed, continues.
/// On any failure it marks that one failed and moves on (requirement #7 from DESIGN.md).
@MainActor
final class TranscodeQueue: ObservableObject {
    @Published private(set) var jobs: [TranscodeJob] = []
    @Published private(set) var isRunning = false
    @Published private(set) var currentJobID: TranscodeJob.ID?

    private let sessionFactory: @MainActor @Sendable (TranscodeJob) -> TranscodeSession
    private var task: Task<Void, Never>?
    private let notifier: TranscodeNotifier?

    init(
        sessionFactory: @escaping @MainActor @Sendable (TranscodeJob) -> TranscodeSession,
        notifier: TranscodeNotifier? = nil
    ) {
        self.sessionFactory = sessionFactory
        self.notifier = notifier
    }

    func enqueue(_ job: TranscodeJob) {
        jobs.append(job)
    }

    func remove(id: TranscodeJob.ID) {
        jobs.removeAll { $0.id == id }
    }

    func start() {
        guard task == nil else { return }
        isRunning = true
        task = Task { [weak self] in
            await self?.runLoop()
            await MainActor.run {
                self?.isRunning = false
                self?.currentJobID = nil
                self?.task = nil
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
        currentJobID = nil
    }

    private func runLoop() async {
        for index in jobs.indices {
            if Task.isCancelled { break }
            guard case .pending = jobs[index].state else { continue }

            currentJobID = jobs[index].id
            jobs[index].state = .analyzing

            let job = jobs[index]
            let session = sessionFactory(job)

            do {
                _ = try await session.run(job: job) { [weak self] progress in
                    Task { @MainActor in
                        guard let self else { return }
                        if let i = self.jobs.firstIndex(where: { $0.id == job.id }) {
                            self.jobs[i].state = .encoding(progress: progress.fraction)
                        }
                    }
                }
                jobs[index].state = .completed
                notifier?.didComplete(job: job)
            } catch {
                let txErr = error as? TranscodeError ?? .unknown
                jobs[index].state = .failed(txErr)
                notifier?.didFail(job: job, error: txErr)
            }
        }
    }
}

extension TranscodeNotifier where Self == SystemNotifier {
    static var system: SystemNotifier { SystemNotifier() }
}

protocol TranscodeNotifier: Sendable {
    func didComplete(job: TranscodeJob)
    func didFail(job: TranscodeJob, error: TranscodeError)
}
