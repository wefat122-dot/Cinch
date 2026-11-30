import Foundation

struct EncodeProgress: Hashable, Sendable {
    /// For 2-pass software encoders, 1 or 2; otherwise 1.
    let pass: Int
    /// 0.0 – 1.0, how much of this pass is done.
    let fraction: Double
    /// Output bytes written so far (may be absent for hardware encode while buffering).
    let bytesWritten: Int64?
    /// Current encode speed in frames per second, when ffmpeg reports it.
    let fps: Double?
    /// Current timecode within the source, e.g. "00:12:34".
    let timeCode: String?

    init(
        pass: Int,
        fraction: Double,
        bytesWritten: Int64? = nil,
        fps: Double? = nil,
        timeCode: String? = nil
    ) {
        self.pass = pass
        self.fraction = fraction
        self.bytesWritten = bytesWritten
        self.fps = fps
        self.timeCode = timeCode
    }
}
