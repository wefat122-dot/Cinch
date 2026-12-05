import Foundation

enum EncoderTier: String, CaseIterable, Identifiable, Sendable {
    case fast
    case precise

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fast: "快速"
        case .precise: "精准"
        }
    }

    var systemImage: String {
        switch self {
        case .fast: "bolt"
        case .precise: "sparkles"
        }
    }

    var subtitle: String {
        switch self {
        case .fast: "硬件编码，速度快"
        case .precise: "x265 两遍编码，画质更好，耗时较长"
        }
    }
}
