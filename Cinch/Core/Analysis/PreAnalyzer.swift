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

/// Samples motion, luminance entropy and cuts on a low-resolution analysis stream.
enum PreAnalyzer {
    static func parseMetadataLog(
        _ text: String,
        duration: TimeInterval,
        sceneThreshold: Double = 0.2
    ) -> ComplexityCurve {
        var buckets: [Int: [Double]] = [:]
        var sceneChanges: [TimeInterval] = []
        var timestamp: Double?
        var difference: Double?
        var entropy = 0.0
        var scene = 0.0

        func flush() {
            guard let timestamp, let difference, timestamp >= 0, timestamp < duration else { return }
            let isCut = scene >= sceneThreshold
            if isCut { sceneChanges.append(timestamp) }
            // Limit the influence of cuts. Entropy keeps static texture in the budget
            // even when the average difference between consecutive frames is small.
            let motion = min(1, max(0, difference) / 24)
            let texture = min(1, max(0, entropy))
            let score = min(1, 0.15 + 0.45 * motion + 0.55 * texture + (isCut ? 0.40 : 0))
            buckets[Int(timestamp), default: []].append(score)
        }

        for line in text.split(whereSeparator: \.isNewline) {
            if let marker = line.range(of: "pts_time:") {
                flush()
                timestamp = line[marker.upperBound...].split(whereSeparator: \.isWhitespace).first.flatMap { Double($0) }
                difference = nil
                entropy = 0
                scene = 0
            } else {
                let pair = line.split(separator: "=", maxSplits: 1)
                guard pair.count == 2, let value = Double(pair[1]), value.isFinite else { continue }
                switch pair[0] {
                case "lavfi.signalstats.YDIF": difference = value
                case "lavfi.entropy.normalized_entropy.normal.Y": entropy = value
                case "lavfi.scd.score": scene = value / 100
                case "lavfi.scene_score": scene = value
                default: break
                }
            }
        }
        flush()

        let samples = buckets.keys.sorted().compactMap { second -> ComplexitySample? in
            guard let scores = buckets[second], let peak = scores.max() else { return nil }
            let mean = scores.reduce(0, +) / Double(scores.count)
            return .init(timestamp: Double(second), complexity: 0.75 * mean + 0.25 * peak)
        }
        guard let peak = samples.map(\.complexity).max() else { return .empty }
        return ComplexityCurve(
            samples: samples,
            sceneChanges: sceneChanges,
            avgComplexity: samples.reduce(0) { $0 + $1.complexity } / Double(samples.count),
            peakComplexity: peak
        )
    }

    /// ffmpeg arguments for the analysis pass. The hardware variant decodes and downscales on
    /// the VideoToolbox engine; it needs the stream's size to compute the scaled height, so
    /// without `video` it falls back to the software arguments.
    static func scanArguments(url: URL, video: VideoStream?, hardware: Bool) -> [String] {
        let tail = "scdet,signalstats,entropy,metadata=mode=print:file=-"
        guard hardware, let video, video.width > 0, video.height > 0 else {
            return [
                "-nostdin", "-hide_banner", "-i", url.path, "-map", "0:v:0",
                "-vf", "setpts=PTS-STARTPTS,fps=4,scale=640:-2,format=yuv420p,\(tail)",
                "-an", "-sn", "-f", "null", "-"
            ]
        }
        let height = Int((640.0 * Double(video.height) / Double(video.width) / 2).rounded()) * 2
        let downloadFormat = video.bitDepth > 8 ? "p010le" : "nv12"
        return [
            "-nostdin", "-hide_banner", "-hwaccel", "videotoolbox",
            "-hwaccel_output_format", "videotoolbox_vld",
            "-i", url.path, "-map", "0:v:0",
            "-vf", "setpts=PTS-STARTPTS,scale_vt=w=640:h=\(max(2, height)),hwdownload,format=\(downloadFormat),fps=4,format=yuv420p,\(tail)",
            "-an", "-sn", "-f", "null", "-"
        ]
    }

    /// Scans with hardware decoding first; if ffmpeg fails (unsupported codec, no engine),
    /// retries once with the software arguments.
    static func scan(
        url: URL,
        duration: TimeInterval,
        video: VideoStream? = nil,
        sceneThreshold: Double = 0.2,
        ffmpegURL: URL? = nil,
        onProgress: (@Sendable (Double, Double?, String?) -> Void)? = nil
    ) async throws -> ComplexityCurve {
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cinch-analysis-\(UUID().uuidString).log")
        try Data().write(to: logURL)
        defer { try? FileManager.default.removeItem(at: logURL) }
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }

        func run(hardware: Bool) async throws {
            let parser = FFmpegProgressParser(totalDuration: duration)
            try await FFmpegProcess.run(
                arguments: scanArguments(url: url, video: video, hardware: hardware),
                ffmpegURL: ffmpegURL,
                standardOutput: log,
                onStderrChunk: { chunk in
                    parser.append(chunk)
                    onProgress?(parser.fractionComplete, parser.fps, parser.timeCode)
                }
            )
        }

        if video == nil {
            try await run(hardware: false)
        } else {
            do {
                try await run(hardware: true)
            } catch TranscodeError.ffmpegFailed {
                try log.truncate(atOffset: 0)
                try log.seek(toOffset: 0)
                try await run(hardware: false)
            }
        }
        return parseMetadataLog(
            try String(contentsOf: logURL, encoding: .utf8),
            duration: duration,
            sceneThreshold: sceneThreshold
        )
    }
}
