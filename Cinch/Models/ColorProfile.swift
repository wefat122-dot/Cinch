import Foundation

enum ColorProfile: Hashable, Sendable {
    case sdr
    case hdr10(metadata: HDR10Metadata?)
    case hlg

    var isHDR: Bool {
        switch self {
        case .sdr: false
        case .hdr10, .hlg: true
        }
    }
}
