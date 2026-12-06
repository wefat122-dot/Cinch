import SwiftUI

struct AudioTrackPicker: View {
    @Binding var plans: [AudioTrackPlan]

    @State private var showsTracks = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("音轨")
                .font(.caption).fontWeight(.semibold)
                .foregroundStyle(.secondary)

            if plans.isEmpty {
                Text("无音轨").font(.caption).foregroundStyle(.tertiary)
            } else {
                Button {
                    showsTracks.toggle()
                } label: {
                    Label("已选 \(plans.filter(\.include).count) / \(plans.count) 条音轨",
                          systemImage: "chevron.down")
                }
                .popover(isPresented: $showsTracks, arrowEdge: .bottom) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(plans.indices, id: \.self) { i in
                                row(for: i)
                            }
                        }
                        .padding()
                    }
                    .frame(width: 390)
                    .frame(height: min(300, CGFloat(plans.count) * 34 + 32))
                }
            }
        }
    }

    @ViewBuilder
    private func row(for i: Int) -> some View {
        let plan = plans[i]
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { plans[i].include },
                set: { plans[i].include = $0 }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(label(for: plan.source))
                        .font(.caption)
                    if plan.source.isCommentary {
                        Text("评论")
                            .font(.caption2)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.orange.opacity(0.2), in: Capsule())
                    }
                    if plan.source.isAtmos {
                        Text("Atmos")
                            .font(.caption2)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.blue.opacity(0.2), in: Capsule())
                    }
                }
            }

            Spacer(minLength: 8)

            Picker("", selection: Binding(
                get: { ActionKey.from(plans[i].action) },
                set: { plans[i].action = $0.toAction(previous: plans[i].action) }
            )) {
                ForEach(ActionKey.allCases.filter { $0.isAvailable(for: plan.source) }, id: \.self) { key in
                    Text(key.displayName).tag(key)
                }
            }
            .labelsHidden()
            .frame(width: 140)
            .disabled(!plans[i].include)
        }
    }

    private func label(for track: AudioTrack) -> String {
        var parts: [String] = []
        parts.append(track.codec.uppercased())
        parts.append(track.channelLayout.isEmpty ? "\(track.channels)ch" : track.channelLayout)
        if let lang = track.language { parts.append(lang) }
        if let title = track.title { parts.append("· \(title)") }
        return parts.joined(separator: " ")
    }

    private enum ActionKey: String, CaseIterable, Hashable {
        case passthrough
        case stereo
        case surround51
        case aac

        static func from(_ action: AudioTrackPlan.Action) -> ActionKey {
            switch action {
            case .passthrough: .passthrough
            case .downmixDolbyStereo: .stereo
            case .downmixDolby51: .surround51
            case .transcodeAAC: .aac
            }
        }

        func toAction(previous: AudioTrackPlan.Action) -> AudioTrackPlan.Action {
            switch self {
            case .passthrough: return .passthrough
            case .stereo: return .downmixDolbyStereo
            case .surround51: return .downmixDolby51
            case .aac:
                if case .transcodeAAC(let kbps) = previous { return .transcodeAAC(bitrate: kbps) }
                return .transcodeAAC(bitrate: 256)
            }
        }

        /// DTS / TrueHD can't be kept as-is in an MP4 that Apple devices play, and a
        /// 5.1 "upmix" of a stereo track makes no sense.
        func isAvailable(for track: AudioTrack) -> Bool {
            switch self {
            case .passthrough: AudioTrackPlanner.canPassthrough(track)
            case .surround51: AudioTrackPlanner.canMake51(track)
            case .stereo, .aac: true
            }
        }

        var displayName: String {
            switch self {
            case .passthrough: "原样保留"
            case .stereo: "Dolby 立体声"
            case .surround51: "Dolby 5.1"
            case .aac: "AAC 256k"
            }
        }
    }
}
