import Foundation

/// Computes a bitrate curve that fits inside `targetSizeMB`, split by complexity.
///
/// Budget split:
///   total ≥ container overhead + audio + subtitle + video
/// Video is then distributed segment-by-segment proportional to complexity,
/// clamped to [0.5× avg, 1.8× avg], then renormalized.
enum BitrateBudget {
    static func compute(
        duration: TimeInterval,
        targetSizeMB: Int,
        complexityCurve: ComplexityCurve,
        audioPlan: [AudioTrackPlan],
        subtitlePlan: SubtitlePlan,
        textSubtitleCount: Int,
        measuredTrackBytes: Int64? = nil
    ) -> BitrateCurve {
        // Callers reject these earlier; never trap on bad input from a probe.
        guard duration.isFinite, duration > 0, targetSizeMB > 0 else {
            return BitrateCurve(avgBitrate: 0, segments: [], vbvMaxrate: 0, vbvBufsize: 0)
        }

        let totalBytes = Int64(targetSizeMB) * 1024 * 1024

        // Container ~1 % + 100 KB per minute.
        let containerOverhead = totalBytes / 100 + Int64(duration / 60) * 100_000

        // Audio + subtitles: the real size once they've been converted, else an estimate.
        let trackBytes = measuredTrackBytes
            ?? audioPlan.reduce(0) { $0 + $1.estimatedBytes(duration: duration) }
            + subtitlePlan.estimatedBytes(duration: duration, textTrackCount: textSubtitleCount)

        let videoBytes = max(totalBytes - containerOverhead - trackBytes, 0)
        let avgVideoBitrate = Int(Double(videoBytes) * 8.0 / duration)   // bps

        let minSegment = Int(Double(avgVideoBitrate) * 0.5)
        let maxSegment = Int(Double(avgVideoBitrate) * 1.8)

        let segments = allocate(
            curve: complexityCurve,
            duration: duration,
            avgBitrate: avgVideoBitrate,
            minBitrate: minSegment,
            maxBitrate: maxSegment,
            targetVideoBits: Int64(videoBytes) * 8
        )

        return BitrateCurve(
            avgBitrate: avgVideoBitrate,
            segments: segments,
            vbvMaxrate: maxSegment,
            vbvBufsize: Int(Double(avgVideoBitrate) * 3.6) // ~2s buffer
        )
    }

    static func allocate(
        curve: ComplexityCurve,
        duration: TimeInterval,
        avgBitrate: Int,
        minBitrate: Int,
        maxBitrate: Int,
        targetVideoBits: Int64
    ) -> [BitrateSegment] {
        // If no complexity samples, one segment at avg.
        if curve.samples.isEmpty || curve.avgComplexity == 0 {
            return [BitrateSegment(start: 0, end: duration, bitrate: avgBitrate)]
        }

        // Segments between consecutive samples; the last extends to `duration`.
        var rawSegments: [(start: TimeInterval, end: TimeInterval, complexity: Double)] = []
        let sorted = curve.samples.sorted { $0.timestamp < $1.timestamp }
        for (i, sample) in sorted.enumerated() {
            let start = i == 0 ? 0 : sample.timestamp
            let end = min(duration, i + 1 < sorted.count ? sorted[i + 1].timestamp : duration)
            if end > start {
                rawSegments.append((start, end, sample.complexity))
            }
        }
        guard !rawSegments.isEmpty else {
            return [BitrateSegment(start: 0, end: duration, bitrate: avgBitrate)]
        }

        // Solve the duration-weighted budget with the limits applied to every
        // iteration, so saturation doesn't push leftover bits into the last shot.
        let weights = rawSegments.map { max(0.05, $0.complexity) }
        func rate(weight: Double, scale: Double) -> Double {
            min(Double(maxBitrate), max(Double(minBitrate), weight * scale))
        }
        var lower = 0.0
        var upper = Double(maxBitrate) / (weights.min() ?? 1)
        for _ in 0..<36 {
            let scale = (lower + upper) / 2
            let bits = zip(rawSegments, weights).reduce(0.0) { sum, pair in
                sum + (pair.0.end - pair.0.start) * rate(weight: pair.1, scale: scale)
            }
            if bits < Double(targetVideoBits) { lower = scale } else { upper = scale }
        }
        let proposed = weights.map { Int(rate(weight: $0, scale: lower)) }

        return zip(rawSegments, proposed).map { seg, br in
            BitrateSegment(start: seg.start, end: seg.end, bitrate: br)
        }
    }
}
