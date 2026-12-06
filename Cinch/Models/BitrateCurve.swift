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

    /// Same shape, every rate multiplied by `factor` (used to correct an overshoot).
    func scaled(by factor: Double) -> BitrateCurve {
        func scale(_ value: Int) -> Int { max(1, Int((Double(value) * factor).rounded())) }
        return BitrateCurve(
            avgBitrate: scale(avgBitrate),
            segments: segments.map { BitrateSegment(start: $0.start, end: $0.end, bitrate: scale($0.bitrate)) },
            vbvMaxrate: scale(vbvMaxrate),
            vbvBufsize: scale(vbvBufsize)
        )
    }
}
