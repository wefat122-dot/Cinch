import Foundation

/// Fine-grained progress reported up to the UI while a job runs.
struct TranscodeProgress: Hashable, Sendable {
    let stage: Stage
    let fraction: Double     // 0.0 – 1.0 within this stage
    let fps: Double?
    let timeCode: String?    // "00:12:34" style

    static let ready = TranscodeProgress(stage: .analyzing, fraction: 0, fps: nil, timeCode: nil)

    enum Stage: Hashable, Sendable {
        case preparingTracks
        case analyzing
        case encoding(pass: Int, totalPasses: Int, isRetry: Bool = false)
        case muxing

        var label: String {
            switch self {
            case .preparingTracks: return "处理音轨和字幕"
            case .analyzing: return "分析"
            case .encoding(let p, let t, let retry):
                let base = t > 1 ? "编码 \(p)/\(t)" : "编码"
                return retry ? "体积超出目标，降低码率重新\(base)" : base
            case .muxing: return "封装"
            }
        }

        var systemImage: String {
            switch self {
            case .preparingTracks: return "waveform"
            case .analyzing: return "waveform.badge.magnifyingglass"
            case .encoding: return "square.grid.3x3.square"
            case .muxing: return "square.stack.3d.down.right"
            }
        }
    }
}
