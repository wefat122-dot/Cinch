import Foundation

struct EncodeProgress: Hashable, Sendable {
    /// For 2-pass software encoders, 1 or 2; otherwise 1.
    let pass: Int
    /// 0.0 – 1.0, how much of this pass is done.
    let fraction: Double
    /// Output bytes written so far (may be absent for hardware encode while buffering).
    let bytesWritten: Int64?
}
