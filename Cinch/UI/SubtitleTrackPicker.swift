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
            Text("外挂")
                .font(.caption).foregroundStyle(.secondary)
            Button(externalLabel) { pickExternalSubtitle() }
                .buttonStyle(.link)
            if case .embedSoft(let url) = plan.externalSubtitle {
                Text(url.lastPathComponent).font(.caption).lineLimit(1)
                Button("移除") {
                    plan.externalSubtitle = .none
                }.buttonStyle(.link)
            }
            if case .burnIn(let url) = plan.externalSubtitle {
                Text(url.lastPathComponent).font(.caption).lineLimit(1)
                Button("移除") {
                    plan.externalSubtitle = .none
                }.buttonStyle(.link)
            }
        }
    }

    private var externalLabel: String {
        switch plan.externalSubtitle {
        case .none: "添加 .srt / .ass…"
        case .embedSoft: "软封装中"
        case .burnIn: "烧录中"
        }
    }

    private func pickExternalSubtitle() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "srt") ?? .plainText,
            UTType(filenameExtension: "ass") ?? .plainText
        ]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let alert = NSAlert()
        alert.messageText = "外挂字幕方式"
        alert.informativeText = "软封装：和内嵌字幕一样可切换 / 关闭。\n烧录：永久画在画面上。"
        alert.addButton(withTitle: "软封装")
        alert.addButton(withTitle: "烧录")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            plan.externalSubtitle = .embedSoft(url: url)
        case .alertSecondButtonReturn:
            plan.externalSubtitle = .burnIn(url: url)
        default:
            break
        }
    }
}
