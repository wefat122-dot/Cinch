import Foundation

enum EncoderTier: String, CaseIterable, Identifiable, Sendable {
    case fast
    case precise

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fast: "⚡ 快速"
        case .precise: "💎 精准"
        }
    }

    var subtitle: String {
        switch self {
        case .fast: "VideoToolbox 硬件"
        case .precise: "x265 2-pass"
        }
    }
}
