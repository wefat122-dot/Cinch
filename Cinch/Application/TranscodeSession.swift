import Foundation

/// Runs one TranscodeJob end-to-end:
/// probe → pre-analyze → budget → encode → mux → delete scratch files.
///
/// Dependencies are injected so the queue can be unit-tested with a mock encoder.
protocol MuxerInvoking: Sendable {
    func mux(
        rawVideo: URL,
        frameRate: Double,
        sourceURL: URL,
        outputURL: URL,
        audioPlan: [AudioTrackPlan],
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack]
    ) async throws
}

struct FFmpegMuxer: MuxerInvoking {
    func mux(
        rawVideo: URL,
        frameRate: Double,
        sourceURL: URL,
        outputURL: URL,
        audioPlan: [AudioTrackPlan],
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack]
    ) async throws {
        let args = MP4Muxer.buildArguments(
            videoURL: rawVideo, frameRate: frameRate,
            sourceURL: sourceURL, outputURL: outputURL,
            audioPlan: audioPlan, subtitlePlan: subtitlePlan,
            subtitleTracks: subtitleTracks
        )
        try await FFmpegProcess.run(arguments: args, onStderrChunk: nil)
    }
}

protocol ComplexityScanning: Sendable {
    func scan(url: URL, duration: TimeInterval) async throws -> ComplexityCurve
}

struct FFmpegComplexityScanner: ComplexityScanning {
    func scan(url: URL, duration: TimeInterval) async throws -> ComplexityCurve {
        try await PreAnalyzer.scan(url: url, duration: duration)
    }
}

struct TranscodeSession: Sendable {
    let encoder: any Encoder
    let muxer: any MuxerInvoking
    let scanner: any ComplexityScanning

    init(
        encoder: any Encoder,
        muxer: any MuxerInvoking = FFmpegMuxer(),
        scanner: any ComplexityScanning = FFmpegComplexityScanner()
    ) {
        self.encoder = encoder
        self.muxer = muxer
        self.scanner = scanner
    }

    func run(
        job: TranscodeJob,
        onProgress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL {
        guard let metadata = job.input.metadata else {
            throw TranscodeError.probeFailed("metadata missing – probe before enqueueing")
        }

        let complexity = try await scanner.scan(url: job.input.url, duration: metadata.duration)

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

        let rawVideo = try await encoder.encode(
            job: job, curve: budget,
            progress: onProgress
        )

        try await muxer.mux(
            rawVideo: rawVideo,
            frameRate: metadata.video.frameRate,
            sourceURL: job.input.url,
            outputURL: job.outputURL,
            audioPlan: job.audioPlan,
            subtitlePlan: job.subtitlePlan,
            subtitleTracks: subtitleTracks
        )

        try? FileManager.default.removeItem(at: rawVideo)
        return job.outputURL
    }
}
