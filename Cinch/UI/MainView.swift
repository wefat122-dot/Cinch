import SwiftUI

struct MainView: View {
    @StateObject private var model = MainViewModel()
    @State private var showAdvanced = false

    var body: some View {
        HSplitView {
            mainColumn
                .frame(minWidth: 440)

            if showAdvanced {
                AdvancedPanel(
                    outputDirectory: $model.outputDirectory,
                    outputNameTemplate: $model.outputNameTemplate,
                    preAnalysisDepth: $model.preAnalysisDepth
                )
                .frame(minWidth: 280, idealWidth: 320)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showAdvanced.toggle()
                } label: {
                    Label("高级", systemImage: "slider.horizontal.3")
                }
            }
        }
    }

    @ViewBuilder
    private var mainColumn: some View {
        VStack(spacing: 16) {
            if model.files.isEmpty {
                DropZoneView(onFilesPicked: model.addFiles)
                    .padding()
            } else {
                fileList
                controls
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var fileList: some View {
        GeometryReader { geometry in
            let scale = min(1.6, max(1, max(geometry.size.width / 680, geometry.size.height / 520)))
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(model.files.indices, id: \.self) { i in
                        FileRowView(
                            file: $model.files[i],
                            onRemove: { model.remove(id: model.files[i].id) },
                            scale: scale, settingsDisabled: model.isRunning
                        )
                    }
                    Button {
                        model.pickMoreFiles()
                    } label: {
                        Label("添加文件", systemImage: "plus.circle")
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
                .padding(16)
            }
            .environment(\.font, .system(size: 13 * scale))
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            Divider()

            HStack(spacing: 24) {
                Text("编码")
                    .foregroundStyle(.secondary)
                TierSegment(selection: $model.tier)
                    .frame(maxWidth: 260)
                Spacer()
            }

            HStack(spacing: 12) {
                Text("体积")
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { Double(model.targetSizeMB) },
                        set: { model.targetSizeMB = Int($0) }
                    ),
                    in: 1000...10000,
                    step: 100
                )
                Text(formattedTargetSize)
                    .monospacedDigit()
                    .frame(width: 72, alignment: .trailing)
            }

            HStack(spacing: 10) {
                Button {
                    if model.isRunning { model.cancel() } else { model.start() }
                } label: {
                    Text(primaryButtonLabel)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(!model.isRunning && !model.hasStartableFiles)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    private var formattedTargetSize: String {
        let gb = Double(model.targetSizeMB) / 1024.0
        return String(format: "%.1f GB", gb)
    }

    private var primaryButtonLabel: String {
        if model.isRunning { return "取消转码" }
        let ready = model.files.filter {
            if case .ready = $0.state { return true }
            return false
        }.count
        return "开始转码（\(ready) 个文件）"
    }
}

@MainActor
final class MainViewModel: ObservableObject {
    @Published var files: [MediaFile] = []
    @Published var tier: EncoderTier = .fast
    @Published var targetSizeMB: Int = 5000
    @Published var outputDirectory: String = ""
    @Published var outputNameTemplate: String = "{name}.transcoded"
    @Published var preAnalysisDepth: String = PreAnalysisDepth.medium.rawValue
    @Published private(set) var isRunning = false

    private var runTask: Task<Void, Never>?
    private let notifier = SystemNotifier()

    var hasStartableFiles: Bool {
        files.contains {
            if case .ready = $0.state { return true }
            return false
        }
    }

    func addFiles(_ urls: [URL]) {
        let newFiles = urls.map { url in
            MediaFile(url: url, state: .analyzing)
        }
        files.append(contentsOf: newFiles)
        for file in newFiles { Task { await self.probe(fileID: file.id) } }
    }

    private func probe(fileID: MediaFile.ID) async {
        guard let url = files.first(where: { $0.id == fileID })?.url else { return }
        let result = await ProbeService.probe(url: url)
        guard let idx = files.firstIndex(where: { $0.id == fileID }) else { return }
        switch result {
        case .success(let metadata):
            files[idx].metadata = metadata
            files[idx].state = .ready
            files[idx].audioPlan = AudioTrackPlanner.plan(metadata.audioTracks)
            files[idx].subtitlePlan = SubtitlePlanner.plan(metadata.subtitleTracks)
        case .failure(let err):
            files[idx].state = .failed(err)
        }
    }

    func pickMoreFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        if panel.runModal() == .OK { addFiles(panel.urls) }
    }

    func remove(id: MediaFile.ID) {
        files.removeAll { $0.id == id }
    }

    func start() {
        guard runTask == nil, !files.isEmpty else { return }
        isRunning = true
        let selectedTier = tier
        let sizeMB = targetSizeMB
        runTask = Task { [weak self] in
            guard let self else { return }
            for i in self.files.indices {
                if Task.isCancelled { break }
                guard self.files[i].metadata != nil,
                      case .ready = self.files[i].state else {
                    continue
                }
                await self.runOne(at: i, tier: selectedTier, targetSizeMB: sizeMB)
            }
            await MainActor.run {
                self.isRunning = false
                self.runTask = nil
            }
        }
    }

    func cancel() {
        runTask?.cancel()
        runTask = nil
        isRunning = false
    }

    private func runOne(at index: Int, tier: EncoderTier, targetSizeMB: Int) async {
        let file = files[index]
        let outputURL = Self.outputURL(for: file)
        let job = TranscodeJob(
            input: file, outputURL: outputURL,
            tier: tier, targetSizeMB: targetSizeMB,
            audioPlan: file.audioPlan,
            subtitlePlan: file.subtitlePlan
        )
        let encoder: any Encoder = tier == .precise
            ? SoftwareEncoder()
            : VideoToolboxFFmpegEncoder()
        let session = TranscodeSession(encoder: encoder)

        let jobID = file.id
        files[index].state = .running(.ready)

        do {
            let output = try await session.run(job: job) { [weak self] progress in
                Task { @MainActor in
                    guard let self,
                          let i = self.files.firstIndex(where: { $0.id == jobID }) else { return }
                    self.files[i].state = .running(progress)
                }
            }
            if let i = files.firstIndex(where: { $0.id == jobID }) {
                files[i].state = .completed(output: output)
                notifier.didComplete(job: job)
            }
        } catch {
            let err = error as? TranscodeError ?? .unknown
            if let i = files.firstIndex(where: { $0.id == jobID }) {
                files[i].state = .failed(err)
                notifier.didFail(job: job, error: err)
            }
        }
    }

    private static func outputURL(for file: MediaFile) -> URL {
        file.url
            .deletingPathExtension()
            .appendingPathExtension("transcoded.mp4")
    }
}

#Preview("Empty") {
    MainView()
        .frame(width: 720, height: 480)
}
