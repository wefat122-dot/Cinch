import SwiftUI
import UniformTypeIdentifiers

/// Empty-state placeholder. Drops are handled by the whole window (`MainView`).
struct DropZoneView: View {
    let isTargeted: Bool
    let onChoose: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "film.stack")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(isTargeted ? Color.accentColor : .secondary)

            VStack(spacing: 6) {
                Text("把 4K 视频拖到这里")
                    .font(.title3)
                Text("支持 MKV、MP4、MOV、TS 等格式，可一次添加多个")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button("选择视频…", action: onChoose)
                .controlSize(.large)
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                    style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                )
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(isTargeted ? Color.accentColor.opacity(0.07) : Color.clear)
                )
        )
    }
}

enum DroppedFiles {
    /// Collects file URLs from drop providers and delivers them once, on the main thread.
    /// The providers' callbacks arrive on arbitrary threads, so results go through a lock.
    static func load(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let collector = URLCollector()
        let group = DispatchGroup()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { collector.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = collector.urls
            MainActor.assumeIsolated {
                if !urls.isEmpty { completion(urls) }
            }
        }
    }
}

private final class URLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []

    func append(_ url: URL) { lock.withLock { storage.append(url) } }
    var urls: [URL] { lock.withLock { storage } }
}

#Preview {
    DropZoneView(isTargeted: false, onChoose: {})
        .padding()
        .frame(width: 600, height: 380)
}
