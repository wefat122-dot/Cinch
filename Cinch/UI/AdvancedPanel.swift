import SwiftUI

struct AdvancedPanel: View {
    @Binding var outputDirectory: String
    @Binding var outputNameTemplate: String
    @Binding var preAnalysisDepth: String

    var body: some View {
        Form {
            Section("输出") {
                HStack {
                    TextField("", text: $outputDirectory, prompt: Text("与源文件同目录"))
                        .textFieldStyle(.roundedBorder)
                    Button("选择…") { pickDirectory() }
                }
                TextField("命名模板", text: $outputNameTemplate, prompt: Text("{name}.transcoded"))
                    .textFieldStyle(.roundedBorder)
            }

            Section("分析") {
                Picker("预分析强度", selection: $preAnalysisDepth) {
                    ForEach(PreAnalysisDepth.allCases) { depth in
                        Text(depth.displayName).tag(depth.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .formStyle(.grouped)
        .padding(.horizontal)
    }

    private func pickDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            outputDirectory = url.path
        }
    }
}

#Preview {
    AdvancedPanel(
        outputDirectory: .constant(""),
        outputNameTemplate: .constant("{name}.transcoded"),
        preAnalysisDepth: .constant("medium")
    )
    .frame(width: 320, height: 360)
}
