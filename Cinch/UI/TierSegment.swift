import SwiftUI

struct TierSegment: View {
    @Binding var selection: EncoderTier

    var body: some View {
        Picker("编码档位", selection: $selection) {
            ForEach(EncoderTier.allCases) { tier in
                Text(tier.displayName).tag(tier)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

#Preview {
    @Previewable @State var tier: EncoderTier = .fast
    return TierSegment(selection: $tier)
        .padding()
        .frame(width: 400)
}
