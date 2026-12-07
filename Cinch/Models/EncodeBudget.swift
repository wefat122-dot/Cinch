import Foundation

/// What an encoder is given to hit the size target: the bitrate curve plus the
/// complexity analysis it was derived from (scene changes etc.).
struct EncodeBudget: Hashable, Sendable {
    let curve: BitrateCurve
    let complexity: ComplexityCurve

    /// Video byte budget implied by the curve.
    var videoBytes: Int64 { curve.totalVideoBits / 8 }

    /// Same shape and complexity, every rate multiplied by `factor`.
    func scaled(by factor: Double) -> EncodeBudget {
        EncodeBudget(curve: curve.scaled(by: factor), complexity: complexity)
    }
}
