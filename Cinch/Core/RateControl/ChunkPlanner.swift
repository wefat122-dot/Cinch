import Foundation

/// A frame range of the source, encoded (or probe-encoded) on its own.
struct EncodeChunk: Hashable, Sendable {
    let startFrame: Int
    let frameCount: Int      // estimated for the last chunk
    let isLast: Bool         // last chunk runs to the end of the source (no -frames:v)
}

/// Splits a video into 20–60 s chunks, preferring scene cuts as boundaries.
enum ChunkPlanner {
    static func chunks(
        totalFrames: Int,
        frameRate: Double,
        sceneChanges: [TimeInterval],
        minSeconds: Double = 20,
        maxSeconds: Double = 60
    ) -> [EncodeChunk] {
        guard totalFrames > 0, frameRate > 0 else { return [] }
        let minFrames = Int((minSeconds * frameRate).rounded(.up))
        let maxFrames = Int((maxSeconds * frameRate).rounded(.down))
        // Under one frame per `maxSeconds` no chunk could hold a frame: encode the clip whole.
        guard maxFrames > 0 else { return [EncodeChunk(startFrame: 0, frameCount: totalFrames, isLast: true)] }
        let tinyRemainder = Int((minSeconds / 2 * frameRate).rounded(.up))
        let cuts = Set(sceneChanges.map { Int(($0 * frameRate).rounded()) }
            .filter { $0 > 0 && $0 < totalFrames }).sorted()

        var result: [EncodeChunk] = []
        var start = 0
        while true {
            let remaining = totalFrames - start
            if remaining <= maxFrames {
                result.append(EncodeChunk(startFrame: start, frameCount: remaining, isLast: true))
                break
            }
            let lo = start + minFrames, hi = start + maxFrames
            let end = cuts.first(where: { $0 >= lo && $0 <= hi }) ?? hi
            if totalFrames - end < tinyRemainder {
                result.append(EncodeChunk(startFrame: start, frameCount: remaining, isLast: true))
                break
            }
            result.append(EncodeChunk(startFrame: start, frameCount: end - start, isLast: false))
            start = end
        }
        return result
    }

    /// Mean complexity of curve samples inside the chunk; curve average if none; 1 if the curve is empty.
    static func complexity(of chunk: EncodeChunk, frameRate: Double, curve: ComplexityCurve) -> Double {
        guard !curve.samples.isEmpty, frameRate > 0 else { return 1 }
        let from = Double(chunk.startFrame) / frameRate
        let to = Double(chunk.startFrame + chunk.frameCount) / frameRate
        let inside = curve.samples.filter { $0.timestamp >= from && $0.timestamp < to }
        guard !inside.isEmpty else { return curve.avgComplexity }
        return inside.reduce(0) { $0 + $1.complexity } / Double(inside.count)
    }
}
