import Foundation

/// Runs one TranscodeJob end-to-end:
/// tracks → pre-analyze → budget → encode → mux → size check → delete scratch files.
///
/// Dependencies are injected so the queue can be unit-tested with a mock encoder.
protocol MuxerInvoking: Sendable {
    /// Converts audio + subtitles into an MP4 of their own before the video is
    /// encoded. `nil` when there's nothing besides video.
    func prepareTracks(
        sourceURL: URL,
        outputURL: URL,
        duration: TimeInterval,
        audioPlan: [AudioTrackPlan],
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack],
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws -> PreparedTracks?

    func mux(
        rawVideo: URL,
        frameRate: Double,
        duration: TimeInterval,
        tracks: PreparedTracks?,
        outputURL: URL,
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack],
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws
}

extension MuxerInvoking {
    func prepareTracks(
        sourceURL: URL,
        outputURL: URL,
        duration: TimeInterval,
        audioPlan: [AudioTrackPlan],
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack],
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws -> PreparedTracks? { nil }
}

struct FFmpegMuxer: MuxerInvoking {
    func prepareTracks(
        sourceURL: URL,
        outputURL: URL,
        duration: TimeInterval,
        audioPlan: [AudioTrackPlan],
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack],
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws -> PreparedTracks? {
        guard let args = MP4Muxer.buildTrackArguments(
            sourceURL: sourceURL, outputURL: outputURL,
            audioPlan: audioPlan, subtitlePlan: subtitlePlan,
            subtitleTracks: subtitleTracks
        ) else { return nil }

        let parser = FFmpegProgressParser(totalDuration: duration)
        try await FFmpegProcess.run(arguments: args, onStderrChunk: { chunk in
            parser.append(chunk)
            onProgress(parser.fractionComplete, nil, parser.timeCode)
        })
        let offset = try await Probe.formatStartTime(url: outputURL)
        return PreparedTracks(url: outputURL, startOffset: offset, bytes: TranscodeSession.fileSize(outputURL))
    }

    func mux(
        rawVideo: URL,
        frameRate: Double,
        duration: TimeInterval,
        tracks: PreparedTracks?,
        outputURL: URL,
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack],
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws {
        let args = MP4Muxer.buildFinalArguments(
            videoURL: rawVideo, frameRate: frameRate, tracks: tracks,
            outputURL: outputURL, subtitlePlan: subtitlePlan,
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
        video: VideoStream?,
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws -> ComplexityCurve
}

struct FFmpegComplexityScanner: ComplexityScanning {
    func scan(
        url: URL,
        duration: TimeInterval,
        video: VideoStream?,
        onProgress: @Sendable @escaping (Double, Double?, String?) -> Void
    ) async throws -> ComplexityCurve {
        try await PreAnalyzer.scan(
            url: url, duration: duration, video: video,
            onProgress: { fraction, fps, time in onProgress(fraction, fps, time) }
        )
    }
}

struct TranscodeSession: Sendable {
    let encoder: any Encoder
    let muxer: any MuxerInvoking
    let scanner: any ComplexityScanning
    let totalPasses: Int
    let tempDirectory: URL

    /// Output may exceed the target by this much before the video is re-encoded.
    static let sizeTolerance = 1.005

    init(
        encoder: any Encoder,
        muxer: any MuxerInvoking = FFmpegMuxer(),
        scanner: any ComplexityScanning = FFmpegComplexityScanner(),
        tempDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        self.encoder = encoder
        self.muxer = muxer
        self.scanner = scanner
        self.totalPasses = type(of: encoder).totalPasses
        self.tempDirectory = tempDirectory
    }

    func run(
        job: TranscodeJob,
        onProgress: @Sendable @escaping (TranscodeProgress) -> Void
    ) async throws -> URL {
        guard let metadata = job.input.metadata else {
            throw TranscodeError.probeFailed("metadata missing – probe before enqueueing")
        }
        guard metadata.duration.isFinite, metadata.duration > 0 else {
            throw TranscodeError.probeFailed("无法读取视频时长")
        }
        guard job.targetSizeMB > 0 else {
            throw TranscodeError.unsupportedSource("目标体积无效")
        }

        // Mux into a sibling `.part` file and rename on success, so a cancelled or
        // failed run never leaves a truncated MP4 under the final name.
        let partialOutput = job.outputURL.appendingPathExtension("part")
        var scratch = Scratch()
        do {
            let prepared = try Self.normalizedSubtitles(job, scratch: &scratch)
            try await runStages(
                job: prepared, metadata: metadata, partialOutput: partialOutput,
                scratch: &scratch, onProgress: onProgress
            )
            try Task.checkCancellation()
            let fm = FileManager.default
            if fm.fileExists(atPath: job.outputURL.path) {
                try fm.removeItem(at: job.outputURL)
            }
            try fm.moveItem(at: partialOutput, to: job.outputURL)
        } catch {
            scratch.removeAll()
            try? FileManager.default.removeItem(at: partialOutput)
            if error is CancellationError { throw TranscodeError.cancelled }
            throw error
        }
        scratch.removeAll()
        return job.outputURL
    }

    /// Temp files owned by one run; all deleted when it ends, however it ends.
    private struct Scratch {
        var urls: [URL] = []
        mutating func add(_ url: URL) { urls.append(url) }
        mutating func remove(_ url: URL) {
            try? FileManager.default.removeItem(at: url)
            urls.removeAll { $0 == url }
        }
        mutating func removeAll() {
            for url in urls { try? FileManager.default.removeItem(at: url) }
            urls.removeAll()
        }
    }

    /// Re-encodes a GBK / Big5 / UTF-16 external subtitle as UTF-8 before ffmpeg sees it.
    private static func normalizedSubtitles(_ job: TranscodeJob, scratch: inout Scratch) throws -> TranscodeJob {
        var job = job
        let external = job.subtitlePlan.externalSubtitle
        let source: URL
        switch external {
        case .none: return job
        case .embedSoft(let url), .burnIn(let url): source = url
        }
        let copy: URL?
        do { copy = try SubtitleTextNormalizer.utf8Copy(of: source) }
        catch { throw TranscodeError.unsupportedSource("外挂字幕无法读取或编码无法识别") }
        guard let copy else { return job }
        scratch.add(copy)
        if case .burnIn = external {
            job.subtitlePlan.externalSubtitle = .burnIn(url: copy)
        } else {
            job.subtitlePlan.externalSubtitle = .embedSoft(url: copy)
        }
        return job
    }

    private func runStages(
        job: TranscodeJob,
        metadata: MediaMetadata,
        partialOutput: URL,
        scratch: inout Scratch,
        onProgress: @Sendable @escaping (TranscodeProgress) -> Void
    ) async throws {
        let subtitleTracks = metadata.subtitleTracks

        // 1. Audio + subtitles first: exact size for the budget, and fail fast.
        onProgress(.init(stage: .preparingTracks, fraction: 0, fps: nil, timeCode: nil))
        let tracksURL = tempDirectory.appendingPathComponent("cinch-\(job.id.uuidString).tracks.mp4")
        scratch.add(tracksURL)
        let tracks = try await muxer.prepareTracks(
            sourceURL: job.input.url, outputURL: tracksURL, duration: metadata.duration,
            audioPlan: job.audioPlan, subtitlePlan: job.subtitlePlan,
            subtitleTracks: subtitleTracks
        ) { fraction, fps, time in
            onProgress(.init(stage: .preparingTracks, fraction: fraction, fps: fps, timeCode: time))
        }

        // 2. Complexity scan.
        try Task.checkCancellation()
        onProgress(.init(stage: .analyzing, fraction: 0, fps: nil, timeCode: nil))
        let complexity = try await scanner.scan(
            url: job.input.url, duration: metadata.duration, video: metadata.video
        ) { fraction, fps, time in
            onProgress(.init(stage: .analyzing, fraction: fraction, fps: fps, timeCode: time))
        }

        try Task.checkCancellation()
        let textCount = SubtitlePlanner.includedTracks(from: subtitleTracks).count
        var budget = EncodeBudget(curve: BitrateBudget.compute(
            duration: metadata.duration,
            targetSizeMB: job.targetSizeMB,
            complexityCurve: complexity,
            audioPlan: job.audioPlan,
            subtitlePlan: job.subtitlePlan,
            textSubtitleCount: textCount,
            measuredTrackBytes: tracks?.bytes
        ), complexity: complexity)
        let targetBytes = Int64(job.targetSizeMB) * 1024 * 1024

        // 3. Encode + mux, then check the real size. One corrective re-encode if the
        //    encoder's rate control overshot.
        for attempt in 1...2 {
            let encoded = try await encode(job: job, budget: budget, attempt: attempt, onProgress: onProgress)
            scratch.add(encoded)

            try Task.checkCancellation()
            onProgress(.init(stage: .muxing, fraction: 0, fps: nil, timeCode: nil))
            try await muxer.mux(
                rawVideo: encoded,
                frameRate: metadata.video.frameRate,
                duration: metadata.duration,
                tracks: tracks,
                outputURL: partialOutput,
                subtitlePlan: job.subtitlePlan,
                subtitleTracks: subtitleTracks
            ) { fraction, fps, time in
                onProgress(.init(stage: .muxing, fraction: fraction, fps: fps, timeCode: time))
            }

            let outputBytes = Self.fileSize(partialOutput)
            let videoBytes = Self.fileSize(encoded)
            scratch.remove(encoded)
            guard attempt == 1,
                  let factor = Self.correctionFactor(
                    outputBytes: outputBytes, videoBytes: videoBytes, budgetBytes: budget.videoBytes,
                    targetBytes: targetBytes
                  )
            else { return }
            budget = budget.scaled(by: factor)
            try? FileManager.default.removeItem(at: partialOutput)
        }
    }

    private func encode(
        job: TranscodeJob,
        budget: EncodeBudget,
        attempt: Int,
        onProgress: @Sendable @escaping (TranscodeProgress) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        let totalPasses = self.totalPasses
        let isRetry = attempt > 1
        return try await encoder.encode(job: job, budget: budget) { ep in
            onProgress(.init(
                stage: .encoding(pass: ep.pass, totalPasses: totalPasses, isRetry: isRetry),
                fraction: ep.fraction,
                fps: ep.fps,
                timeCode: ep.timeCode
            ))
        }
    }

    /// `nil` when the output is within tolerance (or there's no room to fix it).
    /// Otherwise the curve scaled so the video fits what the other tracks leave free.
    static func correctedCurve(
        _ curve: BitrateCurve, outputBytes: Int64, videoBytes: Int64, targetBytes: Int64
    ) -> BitrateCurve? {
        correctionFactor(outputBytes: outputBytes, videoBytes: videoBytes,
                         budgetBytes: curve.totalVideoBits / 8, targetBytes: targetBytes)
            .map { curve.scaled(by: $0) }
    }

    /// The factor to scale the video budget (`budgetBytes`) by, or `nil` when no correction is
    /// needed or possible.
    static func correctionFactor(
        outputBytes: Int64, videoBytes: Int64, budgetBytes: Int64, targetBytes: Int64
    ) -> Double? {
        guard outputBytes > 0, videoBytes > 0,
              Double(outputBytes) > Double(targetBytes) * sizeTolerance else { return nil }
        let otherBytes = outputBytes - videoBytes
        // Aim 1.5 % under the target: rate control lands within ~1 % either way.
        let allowedVideo = Double(targetBytes) * 0.985 - Double(otherBytes)
        guard allowedVideo > 0 else { return nil }
        // The encoder may have used less than its budget (constant quality leaves room), so the
        // budget is the base unless the video ran over it.
        let factor = allowedVideo / Double(max(videoBytes, budgetBytes))
        guard factor < 1 else { return nil }
        return factor
    }

    static func fileSize(_ url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
