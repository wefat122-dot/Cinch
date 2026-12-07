import AppKit
import SwiftUI

/// Owns the file list and runs the transcode queue. One instance per app (single window),
/// shared by the main window and the menu bar commands.
@MainActor
final class MainViewModel: ObservableObject {
    enum Phase: Equatable { case idle, running, stopping }

    @Published var files: [MediaFile] = []
    @Published var tier: EncoderTier {
        didSet { UserDefaults.standard.set(tier.rawValue, forKey: AppSettings.tierKey) }
    }
    /// Decimal GB, matching what Finder shows.
    @Published var targetSizeGB: Double {
        didSet { UserDefaults.standard.set(targetSizeGB, forKey: AppSettings.targetSizeGBKey) }
    }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var currentFileID: MediaFile.ID?

    typealias SessionFactory = @MainActor (EncoderTier) -> TranscodeSession

    private var runTask: Task<Void, Never>?
    private let notifier: (any TranscodeNotifier)?
    private let makeSession: SessionFactory

    static let sizeRange: ClosedRange<Double> = 1...20

    static func defaultSession(for tier: EncoderTier) -> TranscodeSession {
        switch tier {
        case .precise:
            return TranscodeSession(encoder: SoftwareEncoder())
        case .fast:
            return TranscodeSession(encoder: FallbackEncoder(
                primary: ConstantQualityEncoder(), fallback: VideoToolboxFFmpegEncoder()))
        }
    }

    init(
        makeSession: @escaping SessionFactory = MainViewModel.defaultSession,
        notifier: (any TranscodeNotifier)? = SystemNotifier()
    ) {
        self.makeSession = makeSession
        self.notifier = notifier
        let defaults = UserDefaults.standard
        tier = EncoderTier(rawValue: defaults.string(forKey: AppSettings.tierKey) ?? "") ?? .fast
        let stored = defaults.double(forKey: AppSettings.targetSizeGBKey)
        targetSizeGB = Self.sizeRange.contains(stored) ? stored : 5
    }

    // MARK: - Derived state

    var isRunning: Bool { phase != .idle }

    /// BitrateBudget works in MiB.
    var targetSizeMB: Int { Int((targetSizeGB * 1_000_000_000 / 1_048_576).rounded()) }

    var startableCount: Int { files.filter(\.isStartable).count }
    var completedCount: Int { files.filter(\.isCompleted).count }
    var canStart: Bool { phase == .idle && startableCount > 0 }

    var statusText: String {
        switch phase {
        case .stopping:
            return "正在停止…"
        case .running:
            let waiting = startableCount
            return waiting > 0 ? "正在转码 · 还有 \(waiting) 个排队" : "正在转码最后一个文件"
        case .idle:
            var parts: [String] = []
            if startableCount > 0 { parts.append("\(startableCount) 个待转码") }
            if completedCount > 0 { parts.append("\(completedCount) 个已完成") }
            return parts.joined(separator: " · ")
        }
    }

    func isCurrent(_ file: MediaFile) -> Bool { file.id == currentFileID }

    /// Average video bitrate the chosen size leaves for this file.
    func estimatedVideoMbps(for file: MediaFile) -> Double? {
        guard let metadata = file.metadata, metadata.duration > 0 else { return nil }
        let curve = BitrateBudget.compute(
            duration: metadata.duration,
            targetSizeMB: targetSizeMB,
            complexityCurve: .empty,
            audioPlan: file.audioPlan,
            subtitlePlan: file.subtitlePlan,
            textSubtitleCount: SubtitlePlanner.includedTracks(from: metadata.subtitleTracks).count
        )
        return Double(curve.avgBitrate) / 1_000_000
    }

    func targetExceedsSource(_ file: MediaFile) -> Bool {
        guard let size = file.metadata?.fileSize, size > 0 else { return false }
        return Int64(targetSizeMB) * 1_048_576 >= size
    }

    /// Rough floor below which HEVC at that output height visibly breaks down.
    func isBitrateLow(_ mbps: Double, for file: MediaFile) -> Bool {
        guard let video = file.metadata?.video else { return false }
        let height = file.resolution == .original ? video.height : min(video.height, file.resolution.rawValue)
        let floor: Double = height >= 2160 ? 8 : height >= 1440 ? 5 : height >= 1080 ? 3 : 1.5
        return mbps < floor
    }

    // MARK: - File list

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        panel.prompt = "添加"
        if panel.runModal() == .OK { addFiles(panel.urls) }
    }

    func addFiles(_ urls: [URL]) {
        var known = Set(files.map { $0.url.standardizedFileURL })
        var added: [MediaFile] = []
        for url in urls.map(\.standardizedFileURL) where !known.contains(url) {
            known.insert(url)
            added.append(MediaFile(url: url, state: .analyzing))
        }
        files.append(contentsOf: added)
        for file in added { Task { await self.probe(fileID: file.id) } }
    }

    func remove(id: MediaFile.ID) {
        guard id != currentFileID else { return }
        files.removeAll { $0.id == id }
    }

    func clearCompleted() {
        files.removeAll(where: \.isCompleted)
    }

    func retry(id: MediaFile.ID) {
        guard let file = files.first(where: { $0.id == id }), id != currentFileID else { return }
        if file.metadata == nil {
            update(id) { $0.state = .analyzing }
            Task { await probe(fileID: id) }
        } else {
            update(id) { $0.state = .ready }
        }
    }

    private func probe(fileID: MediaFile.ID) async {
        guard let url = files.first(where: { $0.id == fileID })?.url else { return }
        let result = await ProbeService.probe(url: url)
        switch result {
        case .success(let metadata) where metadata.duration <= 0:
            update(fileID) { $0.state = .failed(.unsupportedSource("无法读取视频时长")) }
        case .success(let metadata):
            update(fileID) {
                $0.metadata = metadata
                $0.audioPlan = AudioTrackPlanner.plan(metadata.audioTracks)
                $0.subtitlePlan = SubtitlePlanner.plan(metadata.subtitleTracks)
                $0.state = .ready
            }
        case .failure(let err):
            update(fileID) { $0.state = .failed(err) }
        }
    }

    // MARK: - Queue

    func start() {
        guard canStart else { return }
        phase = .running
        let tier = tier
        let sizeMB = targetSizeMB
        runTask = Task { [weak self] in
            guard let self else { return }
            // Re-query every iteration: files may be added, removed or retried meanwhile.
            while !Task.isCancelled, let next = self.files.first(where: \.isStartable) {
                await self.runOne(id: next.id, tier: tier, targetSizeMB: sizeMB)
            }
            self.phase = .idle
            self.runTask = nil
        }
    }

    func stop() {
        guard phase == .running else { return }
        phase = .stopping
        runTask?.cancel()
    }

    private func runOne(id: MediaFile.ID, tier: EncoderTier, targetSizeMB: Int) async {
        guard let file = files.first(where: { $0.id == id }) else { return }
        currentFileID = id
        defer { currentFileID = nil }
        update(id) { $0.state = .running(.ready) }

        let job = TranscodeJob(
            input: file, outputURL: Self.outputURL(for: file),
            tier: tier, targetSizeMB: targetSizeMB,
            audioPlan: file.audioPlan,
            subtitlePlan: file.subtitlePlan
        )
        let session = makeSession(tier)

        do {
            let output = try await session.run(job: job) { [weak self] progress in
                Task { @MainActor in
                    // Progress callbacks can land after the run finished; never overwrite a final state.
                    self?.update(id) { file in
                        if case .running = file.state { file.state = .running(progress) }
                    }
                }
            }
            update(id) { $0.state = .completed(output: output) }
            if AppSettings.notifyOnFinish { notifier?.didComplete(job: job) }
        } catch {
            let err: TranscodeError = error is CancellationError ? .cancelled : (error as? TranscodeError ?? .unknown)
            update(id) { $0.state = .failed(err) }
            if err != .cancelled, AppSettings.notifyOnFinish { notifier?.didFail(job: job, error: err) }
        }
    }

    private func update(_ id: MediaFile.ID, _ change: (inout MediaFile) -> Void) {
        guard let index = files.firstIndex(where: { $0.id == id }) else { return }
        change(&files[index])
    }

    static func outputURL(for file: MediaFile) -> URL {
        let name = file.url.deletingPathExtension().lastPathComponent + ".transcoded.mp4"
        let directory = AppSettings.outputDirectory ?? file.url.deletingLastPathComponent()
        return directory.appendingPathComponent(name)
    }
}

extension MediaFile {
    var isStartable: Bool {
        if case .ready = state, metadata != nil { return true }
        return false
    }

    var isCompleted: Bool {
        if case .completed = state { return true }
        return false
    }
}
