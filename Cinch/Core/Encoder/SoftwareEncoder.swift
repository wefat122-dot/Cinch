import Foundation

/// Two-pass x265 encoder driven by the embedded ffmpeg binary.
///
/// Produces a raw `.hevc` elementary stream; MP4Muxer later muxes it with audio/subtitles.
final class SoftwareEncoder: Encoder, @unchecked Sendable {
    static let totalPasses = 2
    let preset: X265Options.Preset
    private let tempDirectory: URL
    private let ffmpegURL: URL?

    init(
        preset: X265Options.Preset = .slow,
        tempDirectory: URL = FileManager.default.temporaryDirectory,
        ffmpegURL: URL? = nil
    ) {
        self.preset = preset
        self.tempDirectory = tempDirectory
        self.ffmpegURL = ffmpegURL
    }

    func encode(
        job: TranscodeJob,
        budget: EncodeBudget,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL {
        let duration = job.input.metadata?.duration ?? 0
        let statsFile = tempDirectory.appendingPathComponent("cinch-\(job.id.uuidString).stats")
        let outputURL = tempDirectory.appendingPathComponent("cinch-\(job.id.uuidString).hevc")

        let hdr10 = job.input.metadata?.video.hdr10Metadata
        let primaries = job.input.metadata?.video.colorPrimaries ?? "bt2020"
        let transfer = job.input.metadata?.video.colorTransfer ?? "smpte2084"
        let matrix = job.input.metadata?.video.colorSpace ?? "bt2020nc"

        let chain = VideoFilterBuilder.filterChain(
            subtitlePlan: job.subtitlePlan,
            scaleFilter: job.input.resolution.scaleFilter(for: job.input.metadata?.video),
            pixelFormat: "yuv420p10le",
            video: job.input.metadata?.video
        )
        defer {
            for url in chain?.tempFiles ?? [] {
                try? FileManager.default.removeItem(at: url)
            }
            Self.removeStatsFiles(for: statsFile)
        }

        do {
            try await runPass(
                pass: 1, statsFile: statsFile, outputURL: nil,
                job: job, curve: budget.curve, hdr10: hdr10,
                primaries: primaries, transfer: transfer, matrix: matrix,
                filterString: chain?.filter,
                duration: duration, progress: progress
            )

            try await runPass(
                pass: 2, statsFile: statsFile, outputURL: outputURL,
                job: job, curve: budget.curve, hdr10: hdr10,
                primaries: primaries, transfer: transfer, matrix: matrix,
                filterString: chain?.filter,
                duration: duration, progress: progress
            )
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
        return outputURL
    }

    /// x265 writes `<stats>`, `<stats>.cutree` and `.temp` variants of both; the
    /// cutree file alone can reach several GB on a feature-length 4K source.
    static func removeStatsFiles(for statsFile: URL) {
        let dir = statsFile.deletingLastPathComponent()
        let prefix = statsFile.lastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    private func runPass(
        pass: Int,
        statsFile: URL,
        outputURL: URL?,
        job: TranscodeJob,
        curve: BitrateCurve,
        hdr10: HDR10Metadata?,
        primaries: String?,
        transfer: String?,
        matrix: String?,
        filterString: String?,
        duration: TimeInterval,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws {
        let sourceRate = job.input.metadata?.video.frameRate ?? 0
        let frameRate = sourceRate.isFinite && sourceRate > 0 ? sourceRate : nil
        let x265Params = X265Options.params(
            pass: pass,
            statsFile: statsFile,
            curve: curve,
            hdr10: hdr10,
            colorPrimaries: primaries,
            colorTransfer: transfer,
            colorMatrix: matrix,
            frameRate: frameRate
        )
        let args = X265Options.ffmpegArguments(
            inputURL: job.input.url,
            pass: pass,
            statsFile: statsFile,
            outputURL: outputURL,
            preset: preset,
            scaleFilter: filterString,
            frameRate: frameRate,
            x265Params: x265Params
        )

        let parser = FFmpegProgressParser(totalDuration: duration)
        try await FFmpegProcess.run(
            arguments: args,
            ffmpegURL: ffmpegURL,
            onStderrChunk: { chunk in
                parser.append(chunk)
                progress(.init(
                    pass: pass,
                    fraction: parser.fractionComplete,
                    bytesWritten: nil,
                    fps: parser.fps,
                    timeCode: parser.timeCode
                ))
            }
        )
    }
}
