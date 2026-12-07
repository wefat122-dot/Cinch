import Foundation

struct ChunkPlanInput: Hashable, Sendable {
    let seconds: Double
    let complexity: Double
}

/// Picks per-chunk quality levels (ffmpeg `-q:v`, even values on a 46…74 grid) so the predicted
/// total size fits a byte budget.
enum RatePlanner {
    static let minLevel = 46, maxLevel = 74, step = 2

    enum Outcome: Hashable, Sendable {
        case levels([Int])
        case infeasible(minimumBytes: Int64)
    }

    static func plan(chunks: [ChunkPlanInput], budget: Int64, model: RateModel,
                     correction: Double = 1, maxBytesPerSecond: Double = .infinity,
                     previousLevel: Int? = nil) -> Outcome {
        guard !chunks.isEmpty else { return .levels([]) }
        let grid = Array(stride(from: minLevel, through: maxLevel, by: step))

        func predicted(_ chunk: ChunkPlanInput, _ level: Int) -> Double {
            chunk.seconds * model.bytesPerSecond(level: level, complexity: chunk.complexity) * correction
        }
        func rate(_ chunk: ChunkPlanInput, _ level: Int) -> Double { predicted(chunk, level) / chunk.seconds }

        // 1. Per-chunk level cap (source bitrate); never below minLevel.
        let caps = chunks.map { chunk in
            grid.last { rate(chunk, $0) <= maxBytesPerSecond } ?? minLevel
        }

        // 2. Feasibility at the lowest level.
        let floorTotal = chunks.reduce(0.0) { $0 + predicted($1, minLevel) }
        let available = Double(budget)
        if floorTotal > available {
            return .infeasible(minimumBytes: Int64(floorTotal.rounded(.up)))
        }

        // 3. Highest uniform level (clamped per chunk by its cap) that fits.
        func total(uniform level: Int) -> Double {
            zip(chunks, caps).reduce(0.0) { $0 + predicted($1.0, min(level, $1.1)) }
        }
        let uniform = grid.last { total(uniform: $0) <= available } ?? minLevel
        var levels = caps.map { min(uniform, $0) }

        // 4. Spend what is left on one-step upgrades, cheapest first (ties: lower index first).
        var remaining = available - total(uniform: uniform)
        let upgrades = chunks.indices
            .filter { levels[$0] < caps[$0] }
            .map { (index: $0, cost: predicted(chunks[$0], levels[$0] + step) - predicted(chunks[$0], levels[$0])) }
            .sorted { $0.cost != $1.cost ? $0.cost < $1.cost : $0.index < $1.index }
        for upgrade in upgrades where upgrade.cost <= remaining {
            levels[upgrade.index] += step
            remaining -= upgrade.cost
        }

        // 5. Keep the first chunk close to the previous chunk's level.
        if let previous = previousLevel {
            let limited = min(max(levels[0], previous - step), previous + step)
            levels[0] = min(max(limited, minLevel), caps[0])
        }
        return .levels(levels)
    }

    /// chunk index → lowered level, walking back from the last chunk.
    static func tailCorrection(levels: [Int], actualBytes: [Int64], excess: Int64,
                               model: RateModel) -> [Int: Int] {
        guard excess > 0 else { return [:] }
        let savingFraction = 1 - exp(-Double(step) * model.slope)
        let target = 1.2 * Double(excess)
        var saved = 0.0
        var result: [Int: Int] = [:]
        for index in stride(from: min(levels.count, actualBytes.count) - 1, through: 0, by: -1) {
            guard levels[index] > minLevel else { continue }
            result[index] = levels[index] - step
            saved += Double(actualBytes[index]) * savingFraction
            if saved >= target { break }
        }
        return result
    }

    /// Even level to probe first; probes use this and this + step.
    static func initialProbeLevel(bitsPerPixel: Double) -> Int {
        let raw = 60 + 2 * log(bitsPerPixel / 0.015) / log(1.4)
        guard !raw.isNaN else { return 60 }
        let even = 2 * (raw / 2).rounded()
        return Int(min(max(even, 50), 68))
    }
}
