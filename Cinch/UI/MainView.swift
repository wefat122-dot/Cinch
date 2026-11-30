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
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(model.files.indices, id: \.self) { i in
                    FileRowView(
                        file: $model.files[i],
                        onRemove: { model.remove(id: model.files[i].id) }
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

            Button {
                model.start()
            } label: {
                Text("开始转码（\(model.files.count) 个文件）")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(model.files.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    private var formattedTargetSize: String {
        let gb = Double(model.targetSizeMB) / 1024.0
        return String(format: "%.1f GB", gb)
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
        guard !files.isEmpty else { return }
        for file in files where file.metadata != nil {
            let out = Self.outputURL(for: file)
            let job = TranscodeJob(
                input: file, outputURL: out,
                tier: tier, targetSizeMB: targetSizeMB,
                audioPlan: file.audioPlan,
                subtitlePlan: file.subtitlePlan
            )
            TranscodeQueue.shared.enqueue(job)
        }
        TranscodeQueue.shared.start()
    }

    private static func outputURL(for file: MediaFile) -> URL {
        file.url
            .deletingPathExtension()
            .appendingPathExtension("transcoded.mp4")
    }
}

extension TranscodeQueue {
    static let shared: TranscodeQueue = {
        TranscodeQueue(
            sessionFactory: { job in
                let encoder: any Encoder = job.tier == .precise
                    ? SoftwareEncoder()
                    : VideoToolboxFFmpegEncoder()
                return TranscodeSession(encoder: encoder)
            },
            notifier: SystemNotifier()
        )
    }()
}

#Preview("Empty") {
    MainView()
        .frame(width: 720, height: 480)
}
