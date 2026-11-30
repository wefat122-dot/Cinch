import SwiftUI

struct MainView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.down.to.line")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)

            Text("拖入 4K 视频或点击选择")
                .font(.headline)

            Text("支持 .mkv .mp4 .mov .ts …")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

#Preview {
    MainView()
        .frame(width: 520, height: 360)
}
