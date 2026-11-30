import Foundation

/// Classifies a video stream into an output color profile.
enum HDRDetector {
    static func detect(_ video: VideoStream) -> ColorProfile {
        let colorMeta = ColorMetadata(
            primaries: video.colorPrimaries,
            transfer: video.colorTransfer,
            matrix: video.colorSpace
        )

        if colorMeta.isPQ && colorMeta.isBT2020 {
            return .hdr10(metadata: video.hdr10Metadata)
        }
        if colorMeta.isHLG {
            return .hlg
        }
        // 10-bit BT.2020 without PQ is treated as HDR10 only when MDCV is present.
        if video.bitDepth >= 10, colorMeta.isBT2020, video.hdr10Metadata != nil {
            return .hdr10(metadata: video.hdr10Metadata)
        }
        return .sdr
    }
}
