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
        textSubtitleCount: Int
    ) -> BitrateCurve {
        precondition(duration > 0, "duration must be > 0")
        precondition(targetSizeMB > 0, "targetSizeMB must be > 0")

        let totalBytes = Int64(targetSizeMB) * 1024 * 1024

        // Container ~1 % + 100 KB per minute.
        let containerOverhead = totalBytes / 100 + Int64(duration / 60) * 100_000

        let audioBytes = audioPlan.reduce(0) { $0 + $1.estimatedBytes(duration: duration) }
        let subtitleBytes = subtitlePlan.estimatedBytes(duration: duration, textTrackCount: textSubtitleCount)

        let videoBytes = max(totalBytes - containerOverhead - audioBytes - subtitleBytes, 0)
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
            let start = sample.timestamp
            let end = i + 1 < sorted.count ? sorted[i + 1].timestamp : duration
            if end > start {
                rawSegments.append((start, end, sample.complexity))
            }
        }
        guard !rawSegments.isEmpty else {
            return [BitrateSegment(start: 0, end: duration, bitrate: avgBitrate)]
        }

        // First pass: weight by complexity relative to mean, clamp to [min, max].
        let mean = curve.avgComplexity
        var proposed: [Int] = rawSegments.map { seg in
            let ratio = mean > 0 ? seg.complexity / mean : 1.0
            let unclamped = Double(avgBitrate) * ratio
            return max(minBitrate, min(maxBitrate, Int(unclamped)))
        }

        // Second pass: renormalize so Σ(bitrate × dt) ≈ targetVideoBits.
        let proposedTotal = zip(proposed, rawSegments).reduce(0.0) { sum, pair in
            sum + Double(pair.0) * (pair.1.end - pair.1.start)
        }
        if proposedTotal > 0 {
            let scale = Double(targetVideoBits) / proposedTotal
            for i in proposed.indices {
                let scaled = Int(Double(proposed[i]) * scale)
                proposed[i] = max(minBitrate, min(maxBitrate, scaled))
            }
        }

        // Residual on the last segment so Σ(bitrate × dt) exactly equals target (within clamp).
        let usedBits = zip(proposed, rawSegments).reduce(Int64(0)) { sum, pair in
            sum + Int64(Double(pair.0) * (pair.1.end - pair.1.start))
        }
        let residualBits = targetVideoBits - usedBits
        if let lastIdx = proposed.indices.last {
            let lastDuration = rawSegments[lastIdx].end - rawSegments[lastIdx].start
            if lastDuration > 0 {
                let adjusted = proposed[lastIdx] + Int(Double(residualBits) / lastDuration)
                proposed[lastIdx] = max(minBitrate, min(maxBitrate, adjusted))
            }
        }

        return zip(rawSegments, proposed).map { seg, br in
            BitrateSegment(start: seg.start, end: seg.end, bitrate: br)
        }
    }
}
