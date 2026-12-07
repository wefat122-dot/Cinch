import Foundation

/// Progress of one chunk encode.
struct ChunkProgress: Hashable, Sendable {
    /// 0.0 – 1.0 of the chunk.
    let fraction: Double
    /// Encode speed in frames per second, when ffmpeg reports it.
    var fps: Double? = nil
    /// Seconds of the chunk encoded so far (0 is the chunk's first frame), when ffmpeg reports it.
    var seconds: TimeInterval? = nil
}

protocol ChunkEncoding: Sendable {
    /// Encodes `chunk` of `job`'s source at `level` into raw HEVC at `output`; returns bytes written.
    func encode(chunk: EncodeChunk, level: Int, job: TranscodeJob, output: URL,
                progress: @Sendable @escaping (ChunkProgress) -> Void) async throws -> Int64
}

/// Encodes one chunk with `hevc_videotoolbox` at a constant quality (`-q:v`).
///
/// Chunks seek to `0.5` frame before their first frame (`-ss` before `-i`) so the seek lands on the
/// right frame, then shift timestamps back by that half frame so the first frame sits on output
/// slot 0, as it does in a single run. Left at +0.5 frame, `-fps_mode cfr` may round it up and
/// duplicate it; ffmpeg also adds the file's start time to `-ss`, which pushes it past half a
/// frame whenever audio starts before video (encoder priming). Burned-in subtitles are shifted
/// back to source time. Concatenated chunks are frame-identical to a single-run encode.
struct FFmpegChunkEncoder: ChunkEncoding {
    private let ffmpegURL: URL?

    init(ffmpegURL: URL? = nil) {
        self.ffmpegURL = ffmpegURL
    }

    func encode(chunk: EncodeChunk, level: Int, job: TranscodeJob, output: URL,
                progress: @Sendable @escaping (ChunkProgress) -> Void) async throws -> Int64 {
        let video = job.input.metadata?.video
        let frameRate = Self.effectiveFrameRate(video)
        let chain = VideoFilterBuilder.filterChain(
            subtitlePlan: job.subtitlePlan,
            scaleFilter: job.input.resolution.scaleFilter(for: video),
            pixelFormat: "p010le",
            video: video,
            // Source time of the chunk's first frame: where `alignmentFilter` puts PTS 0.
            timeOffset: Double(chunk.startFrame) / frameRate
        )
        defer {
            for url in chain?.tempFiles ?? [] {
                try? FileManager.default.removeItem(at: url)
            }
        }

        let args = Self.arguments(job: job, chunk: chunk, level: level, filter: chain?.filter, output: output)
        let parser = FFmpegProgressParser(totalDuration: Double(chunk.frameCount) / frameRate)
        do {
            try await FFmpegProcess.run(arguments: args, ffmpegURL: ffmpegURL, onStderrChunk: { data in
                parser.append(data)
                progress(ChunkProgress(fraction: parser.fractionComplete, fps: parser.fps,
                                       seconds: parser.seconds))
            })
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func arguments(job: TranscodeJob, chunk: EncodeChunk, level: Int,
                          filter: String?, output: URL) -> [String] {
        let video = job.input.metadata?.video
        let frameRate = effectiveFrameRate(video)
        var args = ["-y", "-hide_banner"]
        let seek = seekSeconds(startFrame: chunk.startFrame, frameRate: frameRate)
        if seek > 0 { args += ["-ss", String(format: "%.6f", seek)] }
        args += ["-i", job.input.url.path, "-map", "0:v:0"]
        if !chunk.isLast { args += ["-frames:v", "\(chunk.frameCount)"] }
        args += [
            "-c:v", "hevc_videotoolbox", "-pix_fmt", "p010le", "-profile:v", "main10",
            "-q:v", "\(level)", "-prio_speed", "0", "-tag:v", "hvc1", "-allow_sw", "0",
            "-g", "\(Int((frameRate * 4).rounded()))",
            "-fps_mode", "cfr", "-r", String(frameRate)
        ]
        args += VideoToolboxFFmpegEncoder.colorArguments(video: video)
        let filters = [alignmentFilter(startFrame: chunk.startFrame, frameRate: frameRate), filter].compactMap { $0 }
        if !filters.isEmpty { args += ["-vf", filters.joined(separator: ",")] }
        args += ["-an", "-sn", "-f", "hevc", output.path]
        return args
    }

    /// 0 for the first chunk, otherwise half a frame before the chunk's first frame.
    static func seekSeconds(startFrame: Int, frameRate: Double) -> Double {
        guard startFrame > 0, frameRate > 0 else { return 0 }
        return (Double(startFrame) - 0.5) / frameRate
    }

    /// Moves the first frame from `seekSeconds` (half a frame early) to PTS 0; nil without a seek.
    static func alignmentFilter(startFrame: Int, frameRate: Double) -> String? {
        let seek = seekSeconds(startFrame: startFrame, frameRate: frameRate)
        guard seek > 0 else { return nil }
        return String(format: "setpts=PTS-%.6f/TB", Double(startFrame) / frameRate - seek)
    }

    private static func effectiveFrameRate(_ video: VideoStream?) -> Double {
        if let rate = video?.frameRate, rate.isFinite, rate > 0 { return rate }
        return 24
    }
}
