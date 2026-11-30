import SwiftUI

struct FileRowView: View {
    @Binding var file: MediaFile
    let onRemove: () -> Void
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if isExpanded, file.metadata != nil {
                Divider()
                AudioTrackPicker(plans: $file.audioPlan)
                SubtitleTrackPicker(plan: $file.subtitlePlan,
                                    tracks: file.metadata?.subtitleTracks ?? [])
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "film")
                .font(.title2)
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(file.displayName)
                    .font(.body).fontWeight(.medium)
                    .lineLimit(1).truncationMode(.middle)

                Text(summaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                stateView
            }

            Spacer(minLength: 8)

            if file.metadata != nil {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Button {
                onRemove()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
    }

    private var summaryLine: String {
        guard let m = file.metadata else { return "分析中…" }
        let size = ByteCountFormatter.string(fromByteCount: m.fileSize, countStyle: .file)
        let duration = Self.formatDuration(m.duration)
        let resolution = "\(m.video.width)×\(m.video.height)"
        let hdr = m.video.colorTransfer == "smpte2084" ? "HDR10" : "SDR"
        return "\(resolution) \(hdr) · \(duration) · \(size)"
    }

    @ViewBuilder
    private var stateView: some View {
        switch file.state {
        case .pending, .ready, .queued:
            EmptyView()
        case .analyzing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("分析中…").font(.caption).foregroundStyle(.secondary)
            }
        case .encoding(let progress):
            ProgressView(value: progress).frame(maxWidth: 240)
        case .completed:
            Label("完成", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        case .failed(let err):
            Label(errorDescription(err), systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.red).lineLimit(1)
        case .skipped:
            Label("已跳过", systemImage: "forward.fill")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    private func errorDescription(_ error: TranscodeError) -> String {
        switch error {
        case .probeFailed(let msg): "探测失败：\(msg.prefix(40))"
        case .ffmpegFailed(let code, _): "FFmpeg 失败（\(code)）"
        case .vtInitFailed: "VideoToolbox 初始化失败"
        case .unsupportedSource(let msg): "不支持：\(msg)"
        case .cancelled: "已取消"
        case .unknown: "未知错误"
        }
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}
