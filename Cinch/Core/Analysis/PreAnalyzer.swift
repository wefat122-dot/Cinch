import Foundation

/// Per-second complexity sample.
struct ComplexitySample: Hashable, Sendable {
    let timestamp: TimeInterval
    let complexity: Double        // 0.0 – 1.0
}

/// The complexity curve for a whole file: feeds `BitrateBudget`.
struct ComplexityCurve: Hashable, Sendable {
    let samples: [ComplexitySample]
    let sceneChanges: [TimeInterval]
    let avgComplexity: Double
    let peakComplexity: Double

    static let empty = ComplexityCurve(samples: [], sceneChanges: [], avgComplexity: 0, peakComplexity: 0)
}

/// Scans a source with ffmpeg + signalstats to score per-second visual complexity.
///
/// Proxy heuristic in v1: use ffmpeg `signalstats`'s YDIF and scene-detect values from
/// `select='gt(scene,T)'` and compute a smoothed score. Higher = more detail or motion.
enum PreAnalyzer {
    /// Parse ffmpeg metadata output of the form:
    ///     frame:0    pts:0       pts_time:0
    ///     lavfi.signalstats.YDIF=12.5
    ///     lavfi.scene_score=0.00
    /// into a `ComplexityCurve`. The actual ffmpeg subprocess invocation is handled by callers;
    /// this static parse function is the testable kernel.
    static func parseMetadataLog(
        _ text: String,
        duration: TimeInterval,
        sceneThreshold: Double = 0.2
    ) -> ComplexityCurve {
        var samples: [ComplexitySample] = []
        var sceneChanges: [TimeInterval] = []
        var currentTime: TimeInterval = 0
        var currentYDIF: Double? = nil
        var currentScene: Double? = nil

        func flush() {
            guard let ydif = currentYDIF else { return }
            let scene = currentScene ?? 0
            // Normalize: YDIF rarely exceeds 50 in practice; scene score is 0–1.
            let motion = min(1.0, ydif / 30.0)
            let complexity = min(1.0, motion * 0.6 + scene * 0.4)
            samples.append(.init(timestamp: currentTime, complexity: complexity))
            if scene >= sceneThreshold { sceneChanges.append(currentTime) }
            currentYDIF = nil
            currentScene = nil
        }

        for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            if let ptsRange = line.range(of: "pts_time:") {
                flush()
                let tail = line[ptsRange.upperBound...]
                let spec = tail.prefix { $0.isNumber || $0 == "." }
                currentTime = Double(spec) ?? currentTime
            } else if let eq = line.range(of: "lavfi.signalstats.YDIF="),
                      let value = Double(line[eq.upperBound...]) {
                currentYDIF = value
            } else if let eq = line.range(of: "lavfi.scene_score="),
                      let value = Double(line[eq.upperBound...]) {
                currentScene = value
            }
        }
        flush()

        if samples.isEmpty {
            return .empty
        }
        let total = samples.reduce(0.0) { $0 + $1.complexity }
        let avg = total / Double(samples.count)
        let peak = samples.map(\.complexity).max() ?? 0

        _ = duration // reserved for future resampling to a uniform grid
        return ComplexityCurve(
            samples: samples,
            sceneChanges: sceneChanges,
            avgComplexity: avg,
            peakComplexity: peak
        )
    }

    /// Scans the given url via ffmpeg. Requires the embedded ffmpeg binary.
    /// `onProgress` fires with (fraction, fps, timeCode) as ffmpeg reports progress.
    static func scan(
        url: URL,
        duration: TimeInterval,
        sceneThreshold: Double = 0.2,
        ffmpegURL: URL? = nil,
        onProgress: (@Sendable (Double, Double?, String?) -> Void)? = nil
    ) async throws -> ComplexityCurve {
        let args = [
            "-nostdin", "-hide_banner",
            "-i", url.path,
            "-vf", "select='gt(scene,\(sceneThreshold))',signalstats,metadata=mode=print:file=-",
            "-an", "-sn", "-f", "null", "-"
        ]

        let collector = MetadataCollector()
        let parser = FFmpegProgressParser(totalDuration: duration)
        try await FFmpegProcess.run(
            arguments: args,
            ffmpegURL: ffmpegURL,
            onStderrChunk: { chunk in
                Task { await collector.append(chunk) }
                parser.append(chunk)
                onProgress?(parser.fractionComplete, parser.fps, parser.timeCode)
            }
        )
        let text = await collector.text()
        return parseMetadataLog(text, duration: duration, sceneThreshold: sceneThreshold)
    }
}

private actor MetadataCollector {
    private var buffer = Data()
    func append(_ chunk: Data) { buffer.append(chunk) }
    func text() -> String { String(data: buffer, encoding: .utf8) ?? "" }
}
