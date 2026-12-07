import SwiftUI
import AppKit

struct FileRowView: View {
    @Binding var file: MediaFile
    let isCurrent: Bool
    let estimate: BitrateEstimate?
    var scale: CGFloat = 1
    let onRemove: () -> Void
    let onRetry: () -> Void

    /// Previews and snapshots open the settings without a click.
    var startsExpanded = false

    @State private var showsSettings = false

    /// Settings are editable until this file starts; queued files stay editable during a run.
    private var settingsLocked: Bool {
        switch file.state {
        case .running, .completed: true
        default: isCurrent
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            header
            statusView
            if file.metadata != nil, !file.isCompleted {
                Divider()
                settingsSection
            }
        }
        .padding(.vertical, 12 * scale)
        .padding(.horizontal, 14 * scale)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            if isCurrent {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1.5)
            }
        }
        .contextMenu { contextMenuItems }
        .onAppear { if startsExpanded { showsSettings = true } }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "film")
                .font(.system(size: 22 * scale))
                .foregroundStyle(.secondary)
                .frame(width: 28 * scale)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(file.displayName)
                        .font(.system(size: 14 * scale, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    if let badge = dynamicRangeBadge {
                        Text(badge)
                            .font(.system(size: 10 * scale, weight: .semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                Text(summaryLine)
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let estimate, !file.isCompleted {
                    estimateLine(estimate)
                }
            }

            Spacer(minLength: 8)

            trailingActions
        }
    }

    @ViewBuilder
    private func estimateLine(_ estimate: BitrateEstimate) -> some View {
        let text = String(format: "预计视频码率 %.1f Mbps", estimate.mbps)
        if estimate.exceedsSource {
            Label("目标体积大于源文件，转码不会让它变小。可调小目标体积", systemImage: "info.circle")
                .font(.system(size: 11 * scale))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        } else if estimate.isLow {
            Label(text + "，偏低，画质会明显下降。可调大目标体积或降低分辨率", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11 * scale))
                .foregroundStyle(.orange)
                .lineLimit(2)
        } else {
            Text(text)
                .font(.system(size: 11 * scale))
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private var trailingActions: some View {
        HStack(spacing: 10) {
            switch file.state {
            case .analyzing:
                ProgressView().controlSize(.small)
            case .completed(let output):
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([output])
                } label: {
                    Label("在 Finder 中显示", systemImage: "magnifyingglass")
                }
                .buttonStyle(.borderless)
            case .failed:
                Button(action: onRetry) {
                    Label("重试", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
            default:
                EmptyView()
            }

            if !isCurrent {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                        .font(.system(size: 15 * scale))
                }
                .buttonStyle(.plain)
                .help("从列表中移除")
            }
        }
        .font(.system(size: 12 * scale))
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button("在 Finder 中显示源文件") {
            NSWorkspace.shared.activateFileViewerSelecting([file.url])
        }
        if case .completed(let output) = file.state {
            Button("在 Finder 中显示输出文件") {
                NSWorkspace.shared.activateFileViewerSelecting([output])
            }
            Button("打开输出文件") { NSWorkspace.shared.open(output) }
        }
        if case .failed = file.state {
            Button("重试", action: onRetry)
        }
        Divider()
        Button("从列表中移除", role: .destructive, action: onRemove)
            .disabled(isCurrent)
    }

    private var dynamicRangeBadge: String? {
        switch file.metadata?.video.colorTransfer {
        case "smpte2084": "HDR10"
        case "arib-std-b67": "HLG"
        case .some: "SDR"
        case .none: nil
        }
    }

    private var summaryLine: String {
        guard let m = file.metadata else {
            if case .analyzing = file.state { return "正在读取媒体信息…" }
            return file.url.deletingLastPathComponent().path
        }
        let size = ByteCountFormatter.string(fromByteCount: m.fileSize, countStyle: .file)
        return "\(m.video.width)×\(m.video.height) · \(Self.formatDuration(m.duration)) · \(size)"
    }

    // MARK: - Status

    @ViewBuilder
    private var statusView: some View {
        switch file.state {
        case .pending, .ready, .queued, .analyzing, .skipped:
            EmptyView()
        case .running(let p):
            progressView(p)
        case .completed(let output):
            Label(completedText(output), systemImage: "checkmark.circle.fill")
                .font(.system(size: 12 * scale))
                .foregroundStyle(.green)
        case .failed(.cancelled):
            Label("已停止，可点「重试」重新排队", systemImage: "stop.circle")
                .font(.system(size: 12 * scale))
                .foregroundStyle(.secondary)
        case .failed(let err):
            failureView(err)
        }
    }

    private func progressView(_ p: TranscodeProgress) -> some View {
        VStack(alignment: .leading, spacing: 5 * scale) {
            HStack(spacing: 8) {
                Label(p.stage.label, systemImage: p.stage.systemImage)
                    .font(.system(size: 12 * scale, weight: .medium))
                Spacer()
                Text(String(format: "%.1f%%", p.fraction * 100))
                    .font(.system(size: 12 * scale))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Gauge(value: min(max(p.fraction, 0), 1)) { Text(p.stage.label) }
                .gaugeStyle(TranscodeBarStyle(height: 6 * scale))
            HStack(spacing: 10) {
                if let fps = p.fps, fps > 0 {
                    Text(String(format: "%.1f fps", fps))
                }
                if let tc = p.timeCode {
                    Text(tc + (file.metadata.map { " / " + Self.formatHMS($0.duration) } ?? ""))
                }
            }
            .font(.system(size: 11 * scale))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }

    private func completedText(_ output: URL) -> String {
        let bytes = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }
        guard let bytes else { return "已完成" }
        return "已完成 · " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func failureView(_ err: TranscodeError) -> some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            Label(Self.errorDescription(err), systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12 * scale))
                .foregroundStyle(.red)
                .lineLimit(2)
            if let detail = err.detailLine {
                Text(detail)
                    .font(.system(size: 11 * scale, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            if let url = err.logURL {
                Button("显示错误日志") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .buttonStyle(.link)
                    .font(.system(size: 11 * scale))
            }
        }
    }

    // MARK: - Output settings

    /// Same layout as the bottom bar: right-aligned labels in one column, controls
    /// in the next, at the standard 13 pt the controls themselves use (AppKit popups
    /// and buttons don't grow with `scale`, so neither does the text around them).
    /// The chevron sits under the file icon and the labels line up with the file name.
    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { showsSettings.toggle() }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsSettings ? 90 : 0))
                        .frame(width: 28 * scale)
                    HStack(spacing: 6) {
                        Text("输出设置").fontWeight(.medium)
                        Text(settingsSummary).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showsSettings {
                settingsGrid
                    .padding(.leading, 28 * scale + 12)
                    .disabled(settingsLocked)
            }
        }
        .font(.body)
    }

    private var settingsGrid: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                settingsLabel("分辨率")
                Picker("分辨率", selection: $file.resolution) {
                    ForEach(OutputResolution.allCases, id: \.self) { resolution in
                        Text(resolution.label).tag(resolution)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            GridRow {
                settingsLabel("音轨")
                AudioTrackPicker(plans: $file.audioPlan)
            }
            GridRow {
                settingsLabel("字幕")
                SubtitleTrackPicker(
                    plan: $file.subtitlePlan,
                    tracks: file.metadata?.subtitleTracks ?? []
                )
            }
        }
    }

    private func settingsLabel(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    private var settingsSummary: String {
        let audio = "音轨 \(file.audioPlan.filter(\.include).count)/\(file.audioPlan.count)"
        let subtitles: String
        switch file.subtitlePlan.externalSubtitle {
        case .burnIn: subtitles = "烧录外挂字幕"
        case .embedSoft: subtitles = "外挂软字幕"
        case .none:
            let count = SubtitlePlanner.includedTracks(from: file.metadata?.subtitleTracks ?? []).count
            subtitles = file.subtitlePlan.includeEmbedded && count > 0 ? "内嵌字幕 \(count) 条" : "无字幕"
        }
        return [file.resolution.label, audio, subtitles].joined(separator: " · ")
    }

    // MARK: - Formatting

    static func errorDescription(_ error: TranscodeError) -> String {
        switch error {
        case .probeFailed(let msg): "无法读取媒体信息：\(msg.prefix(60))"
        case .ffmpegFailed(let code, _, _): "转码失败（FFmpeg 退出码 \(code)）"
        case .vtInitFailed: "VideoToolbox 初始化失败"
        case .unsupportedSource(let msg): "不支持：\(msg)"
        case .budgetTooSmall(let mb): "目标体积太小：至少需要约 \(mb) MB，或降低分辨率"
        case .cancelled: "已停止"
        case .unknown: "未知错误"
        }
    }

    static func formatHMS(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        if h > 0 { return "\(h) 小时 \(m) 分" }
        if m > 0 { return "\(m) 分钟" }
        return "\(total) 秒"
    }
}

private struct TranscodeBarStyle: GaugeStyle {
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { geometry in
            Capsule()
                .fill(.secondary.opacity(0.2))
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.accentColor)
                        .frame(width: geometry.size.width * configuration.value)
                }
        }
        .frame(height: height)
    }
}
