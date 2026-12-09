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
/// A chunk covers output frames (slots) `startFrame ..< startFrame + frameCount` of what a single
/// run would produce. When the video starts after the file does (`leadIn`), a single run leads with
/// copies of the first frame (`-fps_mode cfr` fills the gap; ffmpeg reports them as `dup=`, measured
/// once per source), so slot `s` shows source frame `s − leadInFrames`. A chunk seeks
/// (`-ss` before `-i`, measured from the file's start like ffmpeg does) to half a frame before that
/// source frame's own time, so the seek never sits on a frame edge, then shifts timestamps back by
/// the half frame so the frame lands on output slot 0. Burned-in subtitles get the frame's
/// single-run time back. Concatenated chunks are frame-identical to a single-run encode.
struct FFmpegChunkEncoder: ChunkEncoding {
    private let ffmpegURL: URL?
    private let leadInCache = LeadInCache()

    init(ffmpegURL: URL? = nil) {
        self.ffmpegURL = ffmpegURL
    }

    func encode(chunk: EncodeChunk, level: Int, job: TranscodeJob, output: URL,
                progress: @Sendable @escaping (ChunkProgress) -> Void) async throws -> Int64 {
        let video = job.input.metadata?.video
        let frameRate = Self.effectiveFrameRate(video)
        let leadIn = video?.leadIn ?? 0
        let leadInFrames = chunk.startFrame > 0
            ? try await measuredLeadInFrames(url: job.input.url, leadIn: leadIn, frameRate: frameRate) : 0
        let chain = VideoFilterBuilder.filterChain(
            subtitlePlan: job.subtitlePlan,
            scaleFilter: job.input.resolution.scaleFilter(for: video),
            pixelFormat: "p010le",
            video: video,
            // Single-run time of the chunk's first frame, which `alignmentFilter` puts at PTS 0.
            timeOffset: Self.sourceTime(startFrame: chunk.startFrame, frameRate: frameRate,
                                        leadIn: leadIn, leadInFrames: leadInFrames)
        )
        defer {
            for url in chain?.tempFiles ?? [] {
                try? FileManager.default.removeItem(at: url)
            }
        }

        let args = Self.arguments(job: job, chunk: chunk, level: level, filter: chain?.filter, output: output,
                                  leadInFrames: leadInFrames)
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
                          filter: String?, output: URL, leadInFrames: Int = 0) -> [String] {
        let video = job.input.metadata?.video
        let frameRate = effectiveFrameRate(video)
        var args = ["-y", "-hide_banner"]
        let seek = seekSeconds(startFrame: chunk.startFrame, frameRate: frameRate,
                               leadIn: video?.leadIn ?? 0, leadInFrames: leadInFrames)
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

    /// 0 for the first chunk; otherwise half a frame before the time of the source frame shown at
    /// `startFrame`, measured from the file's start.
    static func seekSeconds(startFrame: Int, frameRate: Double,
                            leadIn: TimeInterval = 0, leadInFrames: Int = 0) -> Double {
        guard startFrame > 0, frameRate > 0 else { return 0 }
        return max(0, leadIn + (Double(startFrame - leadInFrames) - 0.5) / frameRate)
    }

    /// Single-run timestamp of the chunk's first frame (0 for the first chunk, which isn't shifted).
    static func sourceTime(startFrame: Int, frameRate: Double,
                           leadIn: TimeInterval, leadInFrames: Int) -> Double {
        guard startFrame > 0, frameRate > 0 else { return 0 }
        return leadIn + Double(startFrame - leadInFrames) / frameRate
    }

    /// One frame through the same `-fps_mode cfr` conversion; ffmpeg's `dup=` count is how many
    /// copies of the first frame a single run puts before it.
    static func leadInProbeArguments(url: URL, frameRate: Double) -> [String] {
        ["-hide_banner", "-nostdin", "-i", url.path, "-map", "0:v:0", "-frames:v", "1",
         "-fps_mode", "cfr", "-r", String(frameRate), "-f", "null", "-"]
    }

    /// The last `dup=` in ffmpeg's stats; 0 when it reports none.
    static func parseDupCount(_ stderr: String) -> Int {
        guard let range = stderr.range(of: "dup=", options: .backwards) else { return 0 }
        return Int(stderr[range.upperBound...].prefix { $0.isNumber }) ?? 0
    }

    /// Copies of the first frame before it in a single run; asks ffmpeg once per source and falls
    /// back to the nearest whole frame of the gap if that fails.
    private func measuredLeadInFrames(url: URL, leadIn: TimeInterval, frameRate: Double) async throws -> Int {
        guard leadIn > 0 else { return 0 }
        if let cached = leadInCache.value(for: url) { return cached }
        let log = LeadInCache.Log()
        let frames: Int
        do {
            try await FFmpegProcess.run(arguments: Self.leadInProbeArguments(url: url, frameRate: frameRate),
                                        ffmpegURL: ffmpegURL, onStderrChunk: { log.append($0) })
            frames = Self.parseDupCount(log.text)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            frames = Int((leadIn * frameRate).rounded())
        }
        leadInCache.set(frames, for: url)
        return frames
    }

    /// Moves the first frame from half a frame after the seek to PTS 0; nil for the first chunk.
    static func alignmentFilter(startFrame: Int, frameRate: Double) -> String? {
        guard startFrame > 0, frameRate > 0 else { return nil }
        return String(format: "setpts=PTS-%.6f/TB", 0.5 / frameRate)
    }

    private static func effectiveFrameRate(_ video: VideoStream?) -> Double {
        if let rate = video?.frameRate, rate.isFinite, rate > 0 { return rate }
        return 24
    }
}

/// Per-source lead-in frame counts, measured once and shared by every chunk and probe window.
final class LeadInCache: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL: Int] = [:]

    func value(for url: URL) -> Int? { lock.withLock { values[url] } }
    func set(_ value: Int, for url: URL) { lock.withLock { values[url] = value } }

    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }
}
