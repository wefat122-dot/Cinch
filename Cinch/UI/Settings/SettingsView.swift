import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("通用", systemImage: "gearshape") }
        }
        .frame(width: 420, height: 260)
    }

    private var generalTab: some View {
        Form {
            Section("默认值") {
                Picker("编码档", selection: $settings.defaultTier) {
                    ForEach(EncoderTier.allCases) { t in
                        Text(t.displayName).tag(t.rawValue)
                    }
                }
                Stepper(value: $settings.defaultTargetSizeMB, in: 1000...50000, step: 500) {
                    HStack {
                        Text("默认目标体积")
                        Spacer()
                        Text("\(settings.defaultTargetSizeMB / 1000).\(String(format: "%02d", (settings.defaultTargetSizeMB % 1000) / 10)) GB")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                TextField("输出命名模板", text: $settings.outputNameTemplate)
            }
        }
        .formStyle(.grouped)
    }
}

#Preview {
    SettingsView()
}
