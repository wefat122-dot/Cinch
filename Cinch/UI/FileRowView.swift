import SwiftUI
import AppKit

struct FileRowView: View {
    @Binding var file: MediaFile
    let onRemove: () -> Void
    var scale: CGFloat = 1
    var settingsDisabled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            stateView

            if file.metadata != nil {
                Divider()
                VStack(alignment: .leading, spacing: 10 * scale) {
                    Picker("分辨率上限", selection: $file.resolution) {
                        ForEach(OutputResolution.allCases, id: \.self) { resolution in
                            Text(resolution.label).tag(resolution)
                        }
                    }
                    .pickerStyle(.menu)
                    AudioTrackPicker(plans: $file.audioPlan)
                    SubtitleTrackPicker(plan: $file.subtitlePlan,
                                        tracks: file.metadata?.subtitleTracks ?? [])
                }
                .disabled(settingsDisabled)
            }
        }
        .padding(.vertical, 10 * scale)
        .padding(.horizontal, 12 * scale)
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
                    .font(.system(size: 14 * scale, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)

                Text(summaryLine)
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

            }

            Spacer(minLength: 8)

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
                Text("探测中…").font(.system(size: 12 * scale)).foregroundStyle(.secondary)
            }
        case .running(let p):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Label(p.stage.label, systemImage: p.stage.systemImage)
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 12 * scale)).fontWeight(.medium)
                    Spacer()
                    Text(String(format: "%.1f%%", p.fraction * 100))
                        .font(.system(size: 12 * scale)).monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Gauge(value: min(max(p.fraction, 0), 1)) { Text(p.stage.label) }
                    .gaugeStyle(TranscodeBarStyle(height: 6 * scale))
                HStack(spacing: 10) {
                    if let fps = p.fps {
                        Text("\(String(format: "%.1f", fps)) fps")
                            .font(.system(size: 11 * scale)).monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if let tc = p.timeCode {
                        Text(tc)
                            .font(.system(size: 11 * scale)).monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if let dur = file.metadata?.duration, dur > 0, p.timeCode != nil {
                        Text("/ \(FileRowView.formatHMS(dur))")
                            .font(.system(size: 11 * scale)).monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .completed:
            Label("完成", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12 * scale)).foregroundStyle(.green)
        case .failed(let err):
            failureView(err)
        case .skipped:
            Label("已跳过", systemImage: "forward.fill")
                .font(.system(size: 12 * scale)).foregroundStyle(.orange)
        }
    }

    static func formatHMS(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }

    private func errorDescription(_ error: TranscodeError) -> String {
        switch error {
        case .probeFailed(let msg): "探测失败：\(msg.prefix(40))"
        case .ffmpegFailed(let code, _, _): "FFmpeg 失败（\(code)）"
        case .vtInitFailed: "VideoToolbox 初始化失败"
        case .unsupportedSource(let msg): "不支持：\(msg)"
        case .cancelled: "已取消"
        case .unknown: "未知错误"
        }
    }

    @ViewBuilder
    private func failureView(_ err: TranscodeError) -> some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            Label(errorDescription(err), systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12 * scale)).foregroundStyle(.red).lineLimit(1)
            if let detail = err.detailLine {
                Text(detail)
                    .font(.system(size: 11 * scale, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            if let url = err.logURL {
                HStack(spacing: 8) {
                    Button("显示日志") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .buttonStyle(.link)
                        .font(.system(size: 11 * scale))
                    Button("用控制台打开") { NSWorkspace.shared.open(url) }
                        .buttonStyle(.link)
                        .font(.system(size: 11 * scale))
                }
            }
        }
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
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
