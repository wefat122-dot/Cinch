import Foundation

/// Fast-tier encoder: hits the size budget with constant-quality (`-q:v`) chunks instead of ABR.
///
/// 1. Probe-encodes short windows at two levels and fits a level → bitrate `RateModel`.
/// 2. Splits the source into scene-aligned chunks and encodes them in order, re-planning the
///    remaining chunks after each one against the bytes actually left (closed loop).
/// 3. If the result still overshoots by more than 0.3 %, re-encodes the last chunks one step lower
///    (once; anything left over is `TranscodeSession`'s whole-file correction).
/// 4. Concatenates the chunks into one raw HEVC stream.
final class ConstantQualityEncoder: Encoder, @unchecked Sendable {
    static let totalPasses = 1
    /// Video may exceed the budget by this much before the tail is re-encoded.
    static let tailTolerance = 1.003
    /// Fraction of the source's average bitrate a chunk may use at most.
    static let sourceBitrateCap = 0.9

    private let runner: any ChunkEncoding
    private let tempDirectory: URL

    init(runner: any ChunkEncoding = FFmpegChunkEncoder(),
         tempDirectory: URL = FileManager.default.temporaryDirectory) {
        self.runner = runner
        self.tempDirectory = tempDirectory
    }

    private struct EncodedChunk {
        let url: URL
        let level: Int
        let bytes: Int64
        /// Model prediction at `level`, without correction.
        let predictedBytes: Double
    }

    /// Temp files of one encode; whatever is left is deleted when the encode ends.
    private final class ScratchFiles {
        private(set) var urls: Set<URL> = []
        func add(_ url: URL) -> URL { urls.insert(url); return url }
        func remove(_ url: URL) {
            try? FileManager.default.removeItem(at: url)
            urls.remove(url)
        }
        func removeAll() { for url in urls { remove(url) } }
    }

    func encode(
        job: TranscodeJob,
        budget: EncodeBudget,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL {
        let metadata = job.input.metadata
        let duration = metadata?.duration ?? 0
        let fps = metadata.map { $0.video.frameRate.isFinite && $0.video.frameRate > 0 ? $0.video.frameRate : 24 } ?? 24
        let totalFrames = duration.isFinite && duration > 0 ? Int((duration * fps).rounded(.down)) : 0
        guard let metadata, totalFrames > 0 else {
            throw TranscodeError.unsupportedSource("无法读取视频时长")
        }

        let outputURL = tempDirectory.appendingPathComponent("cinch-\(job.id.uuidString).hevc")
        let scratch = ScratchFiles()
        defer { scratch.removeAll() }

        let windows = ProbeSampler.windows(totalFrames: totalFrames, frameRate: fps)
        let probeFrames = 2 * windows.reduce(0) { $0 + $1.frameCount }
        let totalWork = Double(probeFrames + totalFrames)
        let report: @Sendable (Double, Int64?) -> Void = { framesDone, bytes in
            progress(EncodeProgress(pass: 1, fraction: min(framesDone / totalWork, 1), bytesWritten: bytes))
        }

        do {
            let video = metadata.video
            let bitsPerPixel = (Double(budget.videoBytes) * 8 / duration)
                / (Double(video.width) * Double(video.height) * fps)
            let model = try await probe(
                windows: windows, level: RatePlanner.initialProbeLevel(bitsPerPixel: bitsPerPixel),
                job: job, fps: fps, curve: budget.complexity, scratch: scratch,
                report: { report($0, nil) }
            )

            let chunks = ChunkPlanner.chunks(totalFrames: totalFrames, frameRate: fps,
                                             sceneChanges: budget.complexity.sceneChanges)
            let inputs = chunks.map {
                ChunkPlanInput(seconds: Double($0.frameCount) / fps,
                               complexity: ChunkPlanner.complexity(of: $0, frameRate: fps, curve: budget.complexity))
            }
            let maxBytesPerSecond = metadata.fileSize > 0
                ? Self.sourceBitrateCap * Double(metadata.fileSize) / duration : .infinity
            let targetBytes = Int64(job.targetSizeMB) * 1_048_576

            var encoded: [EncodedChunk] = []
            var used: Int64 = 0
            var framesDone = probeFrames
            for (index, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                let predictedSoFar = encoded.reduce(0) { $0 + $1.predictedBytes }
                let correction = predictedSoFar > 0 ? min(max(Double(used) / predictedSoFar, 0.5), 2) : 1
                let level: Int
                switch RatePlanner.plan(chunks: Array(inputs[index...]), budget: budget.videoBytes - used,
                                        model: model, correction: correction,
                                        maxBytesPerSecond: maxBytesPerSecond,
                                        previousLevel: encoded.last?.level) {
                case .levels(let levels):
                    level = levels[0]
                case .infeasible(let minimumBytes):
                    guard index > 0 else {
                        let missing = Double(minimumBytes + targetBytes - budget.videoBytes)
                        throw TranscodeError.budgetTooSmall(minimumMB: Int((missing / 1_048_576).rounded(.up)))
                    }
                    level = RatePlanner.minLevel
                }

                let url = scratch.add(chunkURL(job: job, name: "chunk-\(index)"))
                let base = Double(framesDone), frames = Double(chunk.frameCount), usedBefore = used
                let bytes = try await runner.encode(chunk: chunk, level: level, job: job, output: url) { fraction in
                    report(base + fraction * frames, usedBefore)
                }
                let predicted = inputs[index].seconds
                    * model.bytesPerSecond(level: level, complexity: inputs[index].complexity)
                encoded.append(EncodedChunk(url: url, level: level, bytes: bytes, predictedBytes: predicted))
                used += bytes
                framesDone += chunk.frameCount
                report(Double(framesDone), used)
            }

            if Double(used) > Double(budget.videoBytes) * Self.tailTolerance {
                let retakes = RatePlanner.tailCorrection(
                    levels: encoded.map(\.level), actualBytes: encoded.map(\.bytes),
                    excess: used - budget.videoBytes, model: model
                )
                for (index, level) in retakes.sorted(by: { $0.key < $1.key }) {
                    try Task.checkCancellation()
                    let url = scratch.add(chunkURL(job: job, name: "chunk-\(index)-retake"))
                    let bytes = try await runner.encode(chunk: chunks[index], level: level, job: job,
                                                        output: url) { _ in }
                    scratch.remove(encoded[index].url)
                    used += bytes - encoded[index].bytes
                    let predicted = inputs[index].seconds
                        * model.bytesPerSecond(level: level, complexity: inputs[index].complexity)
                    encoded[index] = EncodedChunk(url: url, level: level, bytes: bytes, predictedBytes: predicted)
                }
            }
            // Still over with every chunk at the floor: no encode at this resolution can fit,
            // and a whole-file retry with a smaller budget would land on the same floor.
            if Double(used) > Double(budget.videoBytes) * Self.tailTolerance,
               !encoded.contains(where: { $0.level > RatePlanner.minLevel }) {
                let missing = Double(used + targetBytes - budget.videoBytes)
                throw TranscodeError.budgetTooSmall(minimumMB: Int((missing / 1_048_576).rounded(.up)))
            }

            try Task.checkCancellation()
            try Self.concatenate(encoded.map(\.url), into: outputURL, scratch: scratch)
            if let hdr10 = video.hdr10Metadata {
                try VideoToolboxFFmpegEncoder.restoreHDR10Metadata(hdr10, in: outputURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
        return outputURL
    }

    /// Encodes every window at `level` and `level + step`; fits the model from the results.
    private func probe(
        windows: [EncodeChunk], level: Int, job: TranscodeJob, fps: Double, curve: ComplexityCurve,
        scratch: ScratchFiles, report: @Sendable @escaping (Double) -> Void
    ) async throws -> RateModel {
        var observations: [ProbeObservation] = []
        var framesDone = 0
        for (index, window) in windows.enumerated() {
            let seconds = Double(window.frameCount) / fps
            let complexity = ChunkPlanner.complexity(of: window, frameRate: fps, curve: curve)
            for probeLevel in [level, level + RatePlanner.step] {
                try Task.checkCancellation()
                let url = scratch.add(chunkURL(job: job, name: "probe-\(index)-q\(probeLevel)"))
                let base = Double(framesDone), frames = Double(window.frameCount)
                let bytes = try await runner.encode(chunk: window, level: probeLevel, job: job, output: url) {
                    report(base + $0 * frames)
                }
                scratch.remove(url)
                framesDone += window.frameCount
                report(Double(framesDone))
                // A zero sample would make the log-linear fit NaN.
                if bytes > 0, seconds > 0 {
                    observations.append(ProbeObservation(level: probeLevel, seconds: seconds,
                                                         bytes: bytes, complexity: complexity))
                }
            }
        }
        guard let model = RateModel.fit(observations) else {
            throw TranscodeError.unsupportedSource("试编失败")
        }
        return model
    }

    /// `cinch-` prefix so `ScratchSweeper` finds anything a crash leaves behind.
    private func chunkURL(job: TranscodeJob, name: String) -> URL {
        tempDirectory.appendingPathComponent("cinch-\(job.id.uuidString)-\(name).hevc")
    }

    /// Appends the parts in order, deleting each once it's copied.
    private static func concatenate(_ parts: [URL], into output: URL, scratch: ScratchFiles) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        guard fm.createFile(atPath: output.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: output.path])
        }
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }
        for part in parts {
            do {
                let reader = try FileHandle(forReadingFrom: part)
                defer { try? reader.close() }
                while let data = try reader.read(upToCount: 8 << 20), !data.isEmpty {
                    try writer.write(contentsOf: data)
                }
            }
            scratch.remove(part)
        }
    }
}
