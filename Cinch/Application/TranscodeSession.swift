import Foundation

/// Runs one TranscodeJob end-to-end:
/// probe → pre-analyze → budget → encode → mux → delete scratch files.
///
/// Dependencies are injected so the queue can be unit-tested with a mock encoder.
protocol MuxerInvoking: Sendable {
    func mux(
        rawVideo: URL,
        frameRate: Double,
        duration: TimeInterval,
        sourceURL: URL,
        outputURL: URL,
        audioPlan: [AudioTrackPlan],
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack],
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws
}

struct FFmpegMuxer: MuxerInvoking {
    func mux(
        rawVideo: URL,
        frameRate: Double,
        duration: TimeInterval,
        sourceURL: URL,
        outputURL: URL,
        audioPlan: [AudioTrackPlan],
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack],
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws {
        let args = MP4Muxer.buildArguments(
            videoURL: rawVideo, frameRate: frameRate,
            sourceURL: sourceURL, outputURL: outputURL,
            audioPlan: audioPlan, subtitlePlan: subtitlePlan,
            subtitleTracks: subtitleTracks
        )
        let parser = FFmpegProgressParser(totalDuration: duration)
        try await FFmpegProcess.run(arguments: args, onStderrChunk: { chunk in
            parser.append(chunk)
            onProgress(parser.fractionComplete, parser.fps, parser.timeCode)
        })
    }
}

protocol ComplexityScanning: Sendable {
    func scan(
        url: URL,
        duration: TimeInterval,
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws -> ComplexityCurve
}

struct FFmpegComplexityScanner: ComplexityScanning {
    func scan(
        url: URL,
        duration: TimeInterval,
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws -> ComplexityCurve {
        try await PreAnalyzer.scan(
            url: url, duration: duration,
            onProgress: { fraction, fps, time in onProgress(fraction, fps, time) }
        )
    }
}

struct TranscodeSession: Sendable {
    let encoder: any Encoder
    let muxer: any MuxerInvoking
    let scanner: any ComplexityScanning
    let totalPasses: Int

    init(
        encoder: any Encoder,
        muxer: any MuxerInvoking = FFmpegMuxer(),
        scanner: any ComplexityScanning = FFmpegComplexityScanner()
    ) {
        self.encoder = encoder
        self.muxer = muxer
        self.scanner = scanner
        self.totalPasses = type(of: encoder).totalPasses
    }

    func run(
        job: TranscodeJob,
        onProgress: @Sendable @escaping (TranscodeProgress) -> Void
    ) async throws -> URL {
        guard let metadata = job.input.metadata else {
            throw TranscodeError.probeFailed("metadata missing – probe before enqueueing")
        }

        onProgress(.init(stage: .analyzing, fraction: 0, fps: nil, timeCode: nil))
        let complexity = try await scanner.scan(
            url: job.input.url, duration: metadata.duration
        ) { fraction, fps, time in
            onProgress(.init(stage: .analyzing, fraction: fraction, fps: fps, timeCode: time))
        }

        let subtitleTracks = metadata.subtitleTracks
        let textCount = SubtitlePlanner.includedTracks(from: subtitleTracks).count

        let budget = BitrateBudget.compute(
            duration: metadata.duration,
            targetSizeMB: job.targetSizeMB,
            complexityCurve: complexity,
            audioPlan: job.audioPlan,
            subtitlePlan: job.subtitlePlan,
            textSubtitleCount: textCount
        )

        let totalPasses = self.totalPasses
        let rawVideo = try await encoder.encode(job: job, curve: budget) { ep in
            onProgress(.init(
                stage: .encoding(pass: ep.pass, totalPasses: totalPasses),
                fraction: ep.fraction,
                fps: ep.fps,
                timeCode: ep.timeCode
            ))
        }

        onProgress(.init(stage: .muxing, fraction: 0, fps: nil, timeCode: nil))
        try await muxer.mux(
            rawVideo: rawVideo,
            frameRate: metadata.video.frameRate,
            duration: metadata.duration,
            sourceURL: job.input.url,
            outputURL: job.outputURL,
            audioPlan: job.audioPlan,
            subtitlePlan: job.subtitlePlan,
            subtitleTracks: subtitleTracks
        ) { fraction, fps, time in
            onProgress(.init(stage: .muxing, fraction: fraction, fps: fps, timeCode: time))
        }

        try? FileManager.default.removeItem(at: rawVideo)
        return job.outputURL
    }
}
