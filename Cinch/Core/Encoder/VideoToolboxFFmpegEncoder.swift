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
        curve: BitrateCurve,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL {
        let duration = job.input.metadata?.duration ?? 0
        let outputURL = tempDirectory.appendingPathComponent("cinch-\(job.id.uuidString).hevc")

        let chain = VideoFilterBuilder.filterChain(
            subtitlePlan: job.subtitlePlan,
            scaleFilter: job.input.resolution.scaleFilter(for: job.input.metadata?.video),
            pixelFormat: "p010le"
        )
        defer {
            for url in chain?.tempFiles ?? [] {
                try? FileManager.default.removeItem(at: url)
            }
        }

        let args = Self.buildArguments(
            job: job, curve: curve,
            outputURL: outputURL, filterString: chain?.filter
        )
        let parser = FFmpegProgressParser(totalDuration: duration)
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
        return outputURL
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
        if video?.colorPrimaries != nil {
            args.append(contentsOf: ["-color_primaries", video!.colorPrimaries ?? "bt2020"])
        }
        if video?.colorTransfer != nil {
            args.append(contentsOf: ["-color_trc", video!.colorTransfer ?? "smpte2084"])
        }
        if video?.colorSpace != nil {
            args.append(contentsOf: ["-colorspace", video!.colorSpace ?? "bt2020nc"])
        }
        if let filterString {
            args.append(contentsOf: ["-vf", filterString])
        }
        args.append(contentsOf: ["-an", "-sn", "-f", "hevc", outputURL.path])
        return args
    }
}
