import SwiftUI
import UniformTypeIdentifiers

struct SubtitleTrackPicker: View {
    @Binding var plan: SubtitlePlan
    let tracks: [SubtitleTrack]

    /// Just the controls; the settings grid supplies the "字幕" label. Every line
    /// starts at the same edge and uses the inherited text size.
    var body: some View {
        let text = SubtitlePlanner.includedTracks(from: tracks)

        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $plan.includeEmbedded) {
                Text("保留内嵌文本字幕（\(text.count) 条可用）")
            }
            .toggleStyle(.checkbox)
            .disabled(text.isEmpty)

            if text.count > 1 && plan.includeEmbedded {
                HStack(spacing: 8) {
                    Text("默认显示").foregroundStyle(.secondary)
                    Picker("默认显示", selection: Binding(
                        get: { plan.defaultLanguage ?? "" },
                        set: { plan.defaultLanguage = $0.isEmpty ? nil : $0 }
                    )) {
                        ForEach(text, id: \.index) { track in
                            Text(languageLabel(for: track)).tag(track.language ?? "")
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }

            if let graphicalCount, graphicalCount > 0 {
                Text("另有 \(graphicalCount) 条图形字幕会被跳过（MP4 不支持）")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }

            externalSubtitleControls
        }
    }

    private var graphicalCount: Int? {
        let c = tracks.filter { $0.isGraphical }.count
        return c > 0 ? c : nil
    }

    private func languageLabel(for track: SubtitleTrack) -> String {
        var parts: [String] = []
        if let lang = track.language { parts.append(lang) }
        if let title = track.title { parts.append("· \(title)") }
        if parts.isEmpty { parts.append("track \(track.index)") }
        return parts.joined(separator: " ")
    }

    @ViewBuilder
    private var externalSubtitleControls: some View {
        switch plan.externalSubtitle {
        case .none:
            Menu("添加外挂字幕") {
                Button("软字幕（播放时可开关）…") { pickExternalSubtitle(burnIn: false) }
                Button("烧录到画面（无法关闭）…") { pickExternalSubtitle(burnIn: true) }
            }
            .fixedSize()
        case .embedSoft(let url):
            externalLabel(url: url, mode: "软字幕")
        case .burnIn(let url):
            externalLabel(url: url, mode: "烧录")
            if BurnInSubtitleStyle.isASS(url) {
                Toggle(isOn: $plan.assUsesDefaultStyle) {
                    Text("改用默认样式（黑体、白字黑边、自动字号）")
                }
                .toggleStyle(.checkbox)
                .help("关闭时保留字幕文件自带的字体、颜色和大小；位置和特效始终保留")
            }
        }
    }

    private func externalLabel(url: URL, mode: String) -> some View {
        HStack(spacing: 8) {
            Text("外挂 · \(mode)")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
            Text(url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(url.path)
            Button("移除") {
                plan.externalSubtitle = .none
                plan.assUsesDefaultStyle = false
            }
            .buttonStyle(.link)
        }
    }

    private func pickExternalSubtitle(burnIn: Bool) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "srt") ?? .plainText,
            UTType(filenameExtension: "ass") ?? .plainText,
            UTType(filenameExtension: "ssa") ?? .plainText
        ]
        panel.prompt = burnIn ? "烧录" : "添加"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        plan.externalSubtitle = burnIn ? .burnIn(url: url) : .embedSoft(url: url)
    }
}
