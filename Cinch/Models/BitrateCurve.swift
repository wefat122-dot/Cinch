import Foundation

struct BitrateSegment: Hashable, Sendable {
    let start: TimeInterval
    let end: TimeInterval
    let bitrate: Int   // bits per second
}

struct BitrateCurve: Hashable, Sendable {
    /// Average target video bitrate in bps.
    let avgBitrate: Int
    let segments: [BitrateSegment]
    /// VBV maxrate (bps) – HRD/sliding-window peak cap.
    let vbvMaxrate: Int
    /// VBV buffer size (bits).
    let vbvBufsize: Int

    var totalVideoBits: Int64 {
        segments.reduce(0) { sum, seg in
            sum + Int64(Double(seg.bitrate) * (seg.end - seg.start))
        }
    }
}
