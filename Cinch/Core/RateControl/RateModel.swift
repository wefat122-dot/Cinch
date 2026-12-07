import Foundation

/// One probe encode: a sample window encoded at `level`.
struct ProbeObservation: Hashable, Sendable {
    let level: Int
    let seconds: Double
    let bytes: Int64
    let complexity: Double
}

/// ln(bytes/s) ≈ intercept + slope·level + β·ln(complexity / referenceComplexity).
struct RateModel: Hashable, Sendable {
    let intercept: Double            // ln(bytes/s) at level 0 and reference complexity
    let slope: Double                // d ln(bytes/s) per level unit
    let referenceComplexity: Double

    static let defaultSlope = log(1.4) / 2
    static let slopeRange = (log(1.05) / 2)...(log(3.0) / 2)
    static let complexityExponent = 1.0

    /// Least-squares fit; nil when there are no observations.
    static func fit(_ observations: [ProbeObservation]) -> RateModel? {
        guard !observations.isEmpty else { return nil }
        let meanComplexity = observations.map(\.complexity).reduce(0, +) / Double(observations.count)
        let reference = meanComplexity > 0 ? meanComplexity : 1

        let points: [(x: Double, y: Double)] = observations.map { o in
            let c = o.complexity > 0 ? o.complexity : reference
            let rate = Double(o.bytes) / o.seconds
            return (Double(o.level), log(rate) - complexityExponent * log(c / reference))
        }
        let n = Double(points.count)
        let meanX = points.map(\.x).reduce(0, +) / n
        let meanY = points.map(\.y).reduce(0, +) / n
        let sxx = points.map { ($0.x - meanX) * ($0.x - meanX) }.reduce(0, +)
        let sxy = points.map { ($0.x - meanX) * ($0.y - meanY) }.reduce(0, +)

        let rawSlope = sxx > 0 ? sxy / sxx : defaultSlope
        let slope = min(max(rawSlope, slopeRange.lowerBound), slopeRange.upperBound)
        // Keep the line through the centroid after clamping.
        return RateModel(intercept: meanY - slope * meanX, slope: slope, referenceComplexity: reference)
    }

    func bytesPerSecond(level: Int, complexity: Double) -> Double {
        let c = complexity > 0 ? complexity : referenceComplexity
        return exp(intercept + slope * Double(level)) * pow(c / referenceComplexity, Self.complexityExponent)
    }
}
