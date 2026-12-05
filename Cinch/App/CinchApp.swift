import SwiftUI

@main
struct CinchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = MainViewModel()

    var body: some Scene {
        // Single window: the queue is app-wide, a second window would only confuse it.
        Window("Cinch", id: "main") {
            MainView(model: model)
                .onAppear { appDelegate.openFiles = { [model] urls in model.addFiles(urls) } }
        }
        .windowResizability(.contentMinSize)
        .commands { CinchCommands(model: model) }

        Settings {
            SettingsView()
        }
    }
}

struct CinchCommands: Commands {
    @ObservedObject var model: MainViewModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("添加视频…") { model.pickFiles() }
                .keyboardShortcut("o")
        }

        CommandMenu("转码") {
            Button("开始转码") { model.start() }
                .keyboardShortcut("r")
                .disabled(!model.canStart)
            Button("停止") { model.stop() }
                .keyboardShortcut(".")
                .disabled(model.phase != .running)

            Divider()

            Picker("编码档位", selection: $model.tier) {
                ForEach(EncoderTier.allCases) { tier in
                    Text(tier.displayName).tag(tier)
                }
            }
            .pickerStyle(.inline)
            .disabled(model.isRunning)

            Divider()

            Button("清除已完成") { model.clearCompleted() }
                .keyboardShortcut("k")
                .disabled(model.completedCount == 0)
        }
    }
}
