import SwiftUI
import UniformTypeIdentifiers

struct SubtitleTrackPicker: View {
    @Binding var plan: SubtitlePlan
    let tracks: [SubtitleTrack]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("字幕")
                .font(.caption).fontWeight(.semibold)
                .foregroundStyle(.secondary)

            let text = SubtitlePlanner.includedTracks(from: tracks)

            Toggle(isOn: $plan.includeEmbedded) {
                Text("保留内嵌文本字幕（\(text.count) 条可用）")
                    .font(.caption)
            }
            .toggleStyle(.checkbox)
            .disabled(text.isEmpty)

            if text.count > 1 && plan.includeEmbedded {
                Picker(selection: Binding(
                    get: { plan.defaultLanguage ?? "" },
                    set: { plan.defaultLanguage = $0.isEmpty ? nil : $0 }
                )) {
                    ForEach(text, id: \.index) { track in
                        Text(languageLabel(for: track)).tag(track.language ?? "")
                    }
                } label: {
                    Text("默认显示")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 220, alignment: .leading)
            }

            if let graphicalCount = graphicalCount, graphicalCount > 0 {
                Text("图形字幕 \(graphicalCount) 条将被跳过（MP4 不支持）")
                    .font(.caption2).foregroundStyle(.tertiary)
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
        HStack(spacing: 8) {
            switch plan.externalSubtitle {
            case .none:
                Menu("添加外挂字幕") {
                    Button("软字幕（播放时可开关）…") { pickExternalSubtitle(burnIn: false) }
                    Button("烧录到画面（无法关闭）…") { pickExternalSubtitle(burnIn: true) }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            case .embedSoft(let url):
                externalLabel(url: url, mode: "软字幕")
            case .burnIn(let url):
                VStack(alignment: .leading, spacing: 4) {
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
        }
        .font(.caption)
    }

    private func externalLabel(url: URL, mode: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "captions.bubble")
                .foregroundStyle(.secondary)
            Text("外挂（\(mode)）：\(url.lastPathComponent)")
                .lineLimit(1)
                .truncationMode(.middle)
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
