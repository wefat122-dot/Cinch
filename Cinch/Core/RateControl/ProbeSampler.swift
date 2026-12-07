import Foundation

/// Chooses short sample windows spread across the video for probe encodes.
enum ProbeSampler {
    static let windowSeconds = 4.0

    /// Each window is encoded at two levels before the real encode.
    static func windows(totalFrames: Int, frameRate: Double) -> [EncodeChunk] {
        guard totalFrames > 0, frameRate > 0 else { return [] }
        let duration = Double(totalFrames) / frameRate
        if duration <= 6 * windowSeconds {
            return [EncodeChunk(startFrame: 0, frameCount: totalFrames, isLast: false)]
        }
        let count = min(max(Int((duration * 0.03 / windowSeconds).rounded()), 3), 40)
        let size = Int((windowSeconds * frameRate).rounded())
        return (0..<count).map { i in
            let center = (Double(i) + 0.5) / Double(count) * Double(totalFrames)
            let start = min(max(Int((center - Double(size) / 2).rounded()), 0), totalFrames - size)
            return EncodeChunk(startFrame: start, frameCount: size, isLast: false)
        }
    }
}
