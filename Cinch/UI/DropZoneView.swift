import SwiftUI
import UniformTypeIdentifiers

struct DropZoneView: View {
    let onFilesPicked: ([URL]) -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "arrow.down.to.line")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.secondary)

            Text("拖入 4K 视频或点击选择")
                .font(.title3)
                .foregroundStyle(.primary)

            Text("支持 .mkv .mp4 .mov .ts …")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    isHovering ? Color.accentColor : Color.secondary.opacity(0.25),
                    style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                )
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(isHovering ? Color.accentColor.opacity(0.07) : Color.clear)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture { pickFiles() }
        .onDrop(of: [.fileURL], isTargeted: $isHovering, perform: handleDrop)
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        if panel.runModal() == .OK {
            onFilesPicked(panel.urls)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        var urls: [URL] = []
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { urls.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty { onFilesPicked(urls) }
        }
        return true
    }
}

#Preview {
    DropZoneView { urls in print(urls) }
        .padding()
        .frame(width: 520, height: 360)
}
