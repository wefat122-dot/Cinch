import SwiftUI

struct SettingsView: View {
    @AppStorage(AppSettings.outputDirectoryKey) private var outputDirectory = ""
    @AppStorage(AppSettings.notifyKey) private var notifyOnFinish = true

    var body: some View {
        Form {
            Section("输出") {
                Picker("保存位置", selection: usesCustomDirectory) {
                    Text("源文件所在文件夹").tag(false)
                    Text("指定文件夹").tag(true)
                }
                .pickerStyle(.radioGroup)

                if !outputDirectory.isEmpty {
                    LabeledContent("文件夹") {
                        HStack {
                            Text((outputDirectory as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("更改…") { chooseDirectory() }
                        }
                    }
                }
                Text("输出文件命名为「原文件名.transcoded.mp4」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("通知") {
                Toggle("转码完成或失败时发送通知", isOn: $notifyOnFinish)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var usesCustomDirectory: Binding<Bool> {
        Binding(
            get: { !outputDirectory.isEmpty },
            set: { custom in
                if custom { chooseDirectory() } else { outputDirectory = "" }
            }
        )
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            outputDirectory = url.path
        }
    }
}

#Preview {
    SettingsView()
}
