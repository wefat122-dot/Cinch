import Foundation

/// Hardware HEVC encoder that drives `ffmpeg -c:v hevc_videotoolbox`.
///
/// Replaces the direct VT API path: ffmpeg handles decode → pixel transfer → encode →
/// side-data forwarding in one pipeline, which gets HDR10 metadata into the output
/// without the custom VT-callback wiring that was left as a scaffold.
final class VideoToolboxFFmpegEncoder: Encoder, @unchecked Sendable {
    static let totalPasses = 1
    private let tempDirectory: URL
    private let ffmpegURL: URL?

    init(tempDirectory: URL = FileManager.default.temporaryDirectory,
         ffmpegURL: URL? = nil) {
        self.tempDirectory = tempDirectory
        self.ffmpegURL = ffmpegURL
    }

    func encode(
        job: TranscodeJob,
        budget: EncodeBudget,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL {
        let duration = job.input.metadata?.duration ?? 0
        let outputURL = tempDirectory.appendingPathComponent("cinch-\(job.id.uuidString).hevc")

        let chain = VideoFilterBuilder.filterChain(
            subtitlePlan: job.subtitlePlan,
            scaleFilter: job.input.resolution.scaleFilter(for: job.input.metadata?.video),
            pixelFormat: "p010le",
            video: job.input.metadata?.video
        )
        defer {
            for url in chain?.tempFiles ?? [] {
                try? FileManager.default.removeItem(at: url)
            }
        }

        let args = Self.buildArguments(
            job: job, curve: budget.curve,
            outputURL: outputURL, filterString: chain?.filter
        )
        let parser = FFmpegProgressParser(totalDuration: duration)
        do {
            try await FFmpegProcess.run(
                arguments: args,
                ffmpegURL: ffmpegURL,
                onStderrChunk: { chunk in
                    parser.append(chunk)
                    progress(.init(
                        pass: 1,
                        fraction: parser.fractionComplete,
                        bytesWritten: nil,
                        fps: parser.fps,
                        timeCode: parser.timeCode
                    ))
                }
            )
            if let hdr10 = job.input.metadata?.video.hdr10Metadata {
                try Self.restoreHDR10Metadata(hdr10, in: outputURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
        return outputURL
    }

    /// hevc_videotoolbox drops mastering display / CLL side data; write it back as SEI.
    private static func restoreHDR10Metadata(_ hdr10: HDR10Metadata, in url: URL) throws {
        let patched = url.appendingPathExtension("sei")
        defer { try? FileManager.default.removeItem(at: patched) }
        try HEVCSEIInjector.inject(sei: HEVCSEIInjector.seiNAL(for: hdr10), input: url, output: patched)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: patched)
    }

    static func buildArguments(
        job: TranscodeJob,
        curve: BitrateCurve,
        outputURL: URL,
        filterString: String? = nil
    ) -> [String] {
        let video = job.input.metadata?.video
        var args: [String] = [
            "-y", "-hide_banner",
            "-i", job.input.url.path,
            "-map", "0:v:0",
            "-c:v", "hevc_videotoolbox",
            "-pix_fmt", "p010le",
            "-profile:v", "main10",
            "-b:v",       "\(curve.avgBitrate)",
            "-maxrate",   "\(curve.vbvMaxrate)",
            "-bufsize",   "\(curve.vbvBufsize)",
            "-tag:v",     "hvc1",
            "-allow_sw",  "0",
            "-g",         "\(Int((video?.frameRate ?? 24) * 2))"
        ]
        // Resample to the exact rate the muxer stamps on the raw stream, so VFR
        // sources and late-starting video stay in sync with the audio.
        if let rate = video?.frameRate, rate.isFinite, rate > 0 {
            args.append(contentsOf: ["-fps_mode", "cfr", "-r", String(rate)])
        }
        args.append(contentsOf: colorArguments(video: video))
        if let filterString {
            args.append(contentsOf: ["-vf", filterString])
        }
        args.append(contentsOf: ["-an", "-sn", "-f", "hevc", outputURL.path])
        return args
    }

    /// Colour tags for the raw stream; the encoder doesn't copy them from the source on its own.
    static func colorArguments(video: VideoStream?) -> [String] {
        var args: [String] = []
        if let primaries = video?.colorPrimaries { args += ["-color_primaries", primaries] }
        if let transfer = video?.colorTransfer { args += ["-color_trc", transfer] }
        if let space = video?.colorSpace { args += ["-colorspace", space] }
        return args
    }
}
