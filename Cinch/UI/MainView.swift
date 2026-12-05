import SwiftUI

struct MainView: View {
    @ObservedObject var model: MainViewModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            if model.files.isEmpty {
                DropZoneView(isTargeted: isDropTargeted, onChoose: model.pickFiles)
                    .padding(20)
            } else {
                fileList
            }
            Divider()
            BottomBar(model: model)
        }
        .frame(minWidth: 680, minHeight: 460)
        .navigationTitle("Cinch")
        .navigationSubtitle(model.statusText)
        .toolbar { toolbarContent }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            DroppedFiles.load(from: providers) { model.addFiles($0) }
            return true
        }
        .overlay {
            if isDropTargeted && !model.files.isEmpty {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.clearCompleted()
            } label: {
                Label("清除已完成", systemImage: "checkmark.circle.badge.xmark")
            }
            .help("从列表中移除已完成的文件")
            .disabled(model.completedCount == 0)

            Button {
                model.pickFiles()
            } label: {
                Label("添加视频", systemImage: "plus")
            }
            .help("添加视频（⌘O）")
        }
    }

    private var fileList: some View {
        GeometryReader { geometry in
            let scale = min(1.6, max(1, max(geometry.size.width / 760, geometry.size.height / 560)))
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach($model.files) { $file in
                        FileRowView(
                            file: $file,
                            isCurrent: model.isCurrent(file),
                            estimate: estimate(for: file),
                            scale: scale,
                            onRemove: { model.remove(id: file.id) },
                            onRetry: { model.retry(id: file.id) }
                        )
                    }
                }
                .padding(16)
            }
        }
    }

    private func estimate(for file: MediaFile) -> BitrateEstimate? {
        guard let mbps = model.estimatedVideoMbps(for: file) else { return nil }
        return BitrateEstimate(
            mbps: mbps,
            isLow: model.isBitrateLow(mbps, for: file),
            exceedsSource: model.targetExceedsSource(file)
        )
    }
}

struct BitrateEstimate: Equatable {
    let mbps: Double
    let isLow: Bool
    let exceedsSource: Bool
}

/// Global settings for the next run on the left, the primary action on the right.
private struct BottomBar: View {
    @ObservedObject var model: MainViewModel
    @AppStorage(AppSettings.outputDirectoryKey) private var outputDirectory = ""

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("编码").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    HStack(spacing: 10) {
                        Picker("编码", selection: $model.tier) {
                            ForEach(EncoderTier.allCases) { tier in
                                Text(tier.displayName).tag(tier)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        Text(model.tier.subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                GridRow {
                    Text("目标体积").foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Slider(value: $model.targetSizeGB, in: MainViewModel.sizeRange, step: 0.5)
                            .frame(minWidth: 180, maxWidth: 320)
                        Text(String(format: "%.1f GB", model.targetSizeGB))
                            .monospacedDigit()
                            .frame(width: 60, alignment: .trailing)
                    }
                }
                GridRow {
                    Text("保存到").foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text(outputDirectory.isEmpty ? "源文件所在文件夹" : (outputDirectory as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        SettingsLink { Text("更改…") }
                            .buttonStyle(.link)
                    }
                }
            }
            .disabled(model.isRunning)

            Spacer(minLength: 0)

            primaryButton
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch model.phase {
        case .idle:
            Button {
                model.start()
            } label: {
                Label(startTitle, systemImage: "play.fill")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.canStart)
            .help("开始转码（⌘R）")
        case .running:
            Button(role: .destructive) {
                model.stop()
            } label: {
                Label("停止", systemImage: "stop.fill")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .help("停止当前文件并清空排队（⌘.）")
        case .stopping:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在停止…").foregroundStyle(.secondary)
            }
            .frame(minWidth: 140)
        }
    }

    private var startTitle: String {
        let count = model.startableCount
        return count > 1 ? "开始转码（\(count) 个）" : "开始转码"
    }
}

#Preview("Empty") {
    MainView(model: MainViewModel())
        .frame(width: 760, height: 520)
}
