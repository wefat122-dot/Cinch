import Foundation

/// Fast-tier encoder: hits the size budget with constant-quality (`-q:v`) chunks instead of ABR.
///
/// 1. Probe-encodes short windows at two levels and fits a level → bitrate `RateModel`. The
///    model is only trusted near the probed levels (VideoToolbox's rate curve flattens at low
///    levels), so when the plan lands further away the windows are probed again there.
/// 2. Splits the source into scene-aligned chunks and encodes them in order, re-planning the
///    remaining chunks after each one against the bytes actually left (closed loop).
/// 3. While the result overshoots by more than 0.3 %, re-encodes the last chunks one step lower.
///    A stream over that limit is never returned: if lowering can't fix it, `budgetTooSmall`.
/// 4. Concatenates the chunks into one raw HEVC stream.
///
/// A clip of a single chunk (up to 60 s) is probed whole, so a probe encode is the final stream:
/// it probes one level and only tries others while that one misses (`encodeWholeClip`).
final class ConstantQualityEncoder: Encoder, @unchecked Sendable {
    static let totalPasses = 1
    /// Video may exceed the budget by this much at most.
    static let tailTolerance = 1.003
    /// First probe at the bits-per-pixel guess, then up to two more near the planned level.
    static let maxProbeRounds = 3
    /// Tail re-encode rounds before giving up with `budgetTooSmall`.
    static let maxTailRounds = 4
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

    /// Turns work done into `EncodeProgress`. Keeps the last ffmpeg speed and source timecode
    /// between encodes, so the row's "fps  timecode" line doesn't blink at chunk boundaries.
    private final class ProgressReporter: @unchecked Sendable {
        private let lock = NSLock()
        private var fps: Double?
        private var timeCode: String?
        private let totalWork: Double
        private let frameRate: Double
        private let sink: @Sendable (EncodeProgress) -> Void

        init(totalWork: Double, frameRate: Double, sink: @Sendable @escaping (EncodeProgress) -> Void) {
            self.totalWork = totalWork
            self.frameRate = frameRate
            self.sink = sink
        }

        /// `live` is the running encode's ffmpeg progress; `chunk` maps its time back to the
        /// source. Without `chunk` (probe windows, which jump around the source) only the speed is kept.
        func callAsFunction(_ framesDone: Double, bytes: Int64? = nil,
                            live: ChunkProgress? = nil, chunk: EncodeChunk? = nil) {
            let update: EncodeProgress = lock.withLock {
                if let speed = live?.fps { fps = speed }
                if let chunk, let seconds = live?.seconds {
                    timeCode = FFmpegProgressParser.formatTime(Double(chunk.startFrame) / frameRate + seconds)
                }
                return EncodeProgress(pass: 1, fraction: min(framesDone / totalWork, 1),
                                      bytesWritten: bytes, fps: fps, timeCode: timeCode)
            }
            sink(update)
        }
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

        let chunks = ChunkPlanner.chunks(totalFrames: totalFrames, frameRate: fps,
                                         sceneChanges: budget.complexity.sceneChanges)
        // One chunk: probe with the chunk itself (same ffmpeg arguments, so a probe output is
        // exactly what the real encode would write) instead of sample windows.
        let wholeClip = chunks.count == 1
        let sampled = wholeClip ? [] : ProbeSampler.windows(totalFrames: totalFrames, frameRate: fps)
        let probeRoundFrames = 2 * sampled.reduce(0) { $0 + $1.frameCount }
        // Room for every probe round up front, so the fraction never goes backwards. A whole clip
        // reserves one encode per probe round; any further probe stays at 1.
        let totalWork = wholeClip
            ? Double(Self.maxProbeRounds * totalFrames)
            : Double(Self.maxProbeRounds * probeRoundFrames + totalFrames)
        let report = ProgressReporter(totalWork: totalWork, frameRate: fps, sink: progress)

        do {
            let video = metadata.video
            let inputs = chunks.map {
                ChunkPlanInput(seconds: Double($0.frameCount) / fps,
                               complexity: ChunkPlanner.complexity(of: $0, frameRate: fps, curve: budget.complexity))
            }
            let maxBytesPerSecond = metadata.fileSize > 0
                ? Self.sourceBitrateCap * Double(metadata.fileSize) / duration : .infinity
            let targetBytes = Int64(job.targetSizeMB) * 1_048_576
            func budgetTooSmall(needing bytes: Int64) -> TranscodeError {
                .budgetTooSmall(minimumMB: Self.minimumMB(needing: bytes, videoBudget: budget.videoBytes,
                                                          targetBytes: targetBytes))
            }

            let bitsPerPixel = (Double(budget.videoBytes) * 8 / duration)
                / (Double(video.width) * Double(video.height) * fps)
            let firstProbeLevel = RatePlanner.initialProbeLevel(bitsPerPixel: bitsPerPixel)
            var encoded: [EncodedChunk] = []
            var used: Int64 = 0
            let model: RateModel
            if wholeClip {
                let result = try await encodeWholeClip(
                    chunks[0], input: inputs[0], firstLevel: firstProbeLevel, budget: budget.videoBytes,
                    maxBytesPerSecond: maxBytesPerSecond, job: job, scratch: scratch,
                    tooSmall: budgetTooSmall(needing:), report: { report($0, live: $1, chunk: chunks[0]) }
                )
                model = result.model
                encoded = [result.chunk]
                used = result.chunk.bytes
                report(totalWork, bytes: used)
            } else {
                // 1. Probe, re-probing near the planned level while the plan lands away from the probes.
                var probeLevel = firstProbeLevel
                var fitted = try await probe(windows: sampled, level: probeLevel, job: job, fps: fps,
                                             curve: budget.complexity, scratch: scratch,
                                             report: { report($0, live: $1) })
                for round in 1..<Self.maxProbeRounds {
                    let planned = Self.plannedLevel(RatePlanner.plan(
                        chunks: inputs, budget: budget.videoBytes, model: fitted, maxBytesPerSecond: maxBytesPerSecond
                    ), inputs: inputs)
                    let next = min(planned, RatePlanner.maxLevel - RatePlanner.step)
                    // The pair (p, p + step) predicts well from one step below to one step above it.
                    guard next < probeLevel - RatePlanner.step || next > probeLevel + 2 * RatePlanner.step else { break }
                    probeLevel = next
                    let base = Double(round * probeRoundFrames)
                    fitted = try await probe(windows: sampled, level: probeLevel, job: job, fps: fps,
                                             curve: budget.complexity, scratch: scratch,
                                             report: { report(base + $0, live: $1) })
                }
                model = fitted
                var framesDone = Self.maxProbeRounds * probeRoundFrames
                report(Double(framesDone))

                // 2. Closed loop.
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
                        guard index > 0 else { throw budgetTooSmall(needing: minimumBytes) }
                        level = RatePlanner.minLevel
                    }

                    let url = scratch.add(chunkURL(job: job, name: "chunk-\(index)"))
                    let base = Double(framesDone), frames = Double(chunk.frameCount), usedBefore = used
                    let bytes = try await runner.encode(chunk: chunk, level: level, job: job, output: url) { p in
                        report(base + p.fraction * frames, bytes: usedBefore, live: p, chunk: chunk)
                    }
                    let predicted = inputs[index].seconds
                        * model.bytesPerSecond(level: level, complexity: inputs[index].complexity)
                    encoded.append(EncodedChunk(url: url, level: level, bytes: bytes, predictedBytes: predicted))
                    used += bytes
                    framesDone += chunk.frameCount
                    report(Double(framesDone), bytes: used)
                }
            }

            // 3. Tail rounds. One VideoToolbox step can save far less than the model says (or
            //    nothing), so each round asks for the excess divided by the savings ratio last seen.
            var savingsRatio = 1.0
            for round in 1...Self.maxTailRounds {
                guard Double(used) > Double(budget.videoBytes) * Self.tailTolerance,
                      encoded.contains(where: { $0.level > RatePlanner.minLevel }) else { break }
                let excess = Double(used - budget.videoBytes) / savingsRatio
                let retakes = RatePlanner.tailCorrection(
                    levels: encoded.map(\.level), actualBytes: encoded.map(\.bytes),
                    excess: Int64(excess.rounded(.up)), model: model
                )
                var predictedSaving = 0.0, actualSaving: Int64 = 0
                for (index, level) in retakes.sorted(by: { $0.key < $1.key }) {
                    try Task.checkCancellation()
                    let old = encoded[index]
                    let url = scratch.add(chunkURL(job: job, name: "chunk-\(index)-retake-\(round)"))
                    let bytes = try await runner.encode(chunk: chunks[index], level: level, job: job,
                                                        output: url) { _ in }
                    scratch.remove(old.url)
                    let rate = { model.bytesPerSecond(level: $0, complexity: inputs[index].complexity) }
                    predictedSaving += Double(old.bytes) * (1 - rate(level) / rate(old.level))
                    actualSaving += old.bytes - bytes
                    used += bytes - old.bytes
                    encoded[index] = EncodedChunk(url: url, level: level, bytes: bytes,
                                                  predictedBytes: inputs[index].seconds * rate(level))
                }
                if predictedSaving > 0 {
                    savingsRatio = min(max(Double(actualSaving) / predictedSaving, 0.1), 1)
                }
            }
            // Never hand back a stream over budget: the whole-file retry would start from the
            // same probes and land in the same place.
            if Double(used) > Double(budget.videoBytes) * Self.tailTolerance {
                throw budgetTooSmall(needing: used)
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
        scratch: ScratchFiles, report: @Sendable @escaping (Double, ChunkProgress?) -> Void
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
                    report(base + $0.fraction * frames, $0)
                }
                scratch.remove(url)
                framesDone += window.frameCount
                report(Double(framesDone), nil)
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

    /// Encodes a clip that is a single chunk. The chunk is its own probe, so the output is one of
    /// the probe encodes: `firstLevel` first, kept when it fits and one step up is predicted not
    /// to. Otherwise the next probe is the level the model plans (lower when the last one missed,
    /// higher when there is room), always strictly between the best fit and the lowest miss so far.
    /// The model has `RateModel.defaultSlope` until two levels are probed. A probe fits when it is
    /// within `tailTolerance` of the budget and, above the floor, under the source-bitrate cap.
    /// `budgetTooSmall` is only thrown once the floor level has been encoded and missed, so the
    /// suggested size comes from its real bytes.
    private func encodeWholeClip(
        _ chunk: EncodeChunk, input: ChunkPlanInput, firstLevel: Int, budget: Int64,
        maxBytesPerSecond: Double, job: TranscodeJob, scratch: ScratchFiles,
        tooSmall: (Int64) -> TranscodeError, report: @Sendable @escaping (Double, ChunkProgress?) -> Void
    ) async throws -> (chunk: EncodedChunk, model: RateModel) {
        func fits(_ level: Int, _ bytes: Int64) -> Bool {
            Double(bytes) <= Double(budget) * Self.tailTolerance
                && (level == RatePlanner.minLevel || Double(bytes) / input.seconds <= maxBytesPerSecond)
        }
        var probes: [Int: (url: URL, bytes: Int64)] = [:]
        var observations: [ProbeObservation] = []
        var bestFit: Int? { probes.filter { fits($0.key, $0.value.bytes) }.keys.max() }
        var lowestMiss: Int? { probes.filter { !fits($0.key, $0.value.bytes) }.keys.min() }
        var model: RateModel
        var level = min(max(firstLevel, RatePlanner.minLevel), RatePlanner.maxLevel)
        search: while true {
            try Task.checkCancellation()
            let url = scratch.add(chunkURL(job: job, name: "probe-0-q\(level)"))
            let base = Double(probes.count * chunk.frameCount), frames = Double(chunk.frameCount)
            let bytes = try await runner.encode(chunk: chunk, level: level, job: job, output: url) {
                report(base + $0.fraction * frames, $0)
            }
            probes[level] = (url, bytes)
            report(base + frames, nil)
            // A zero sample would make the log-linear fit NaN.
            if bytes > 0 {
                observations.append(ProbeObservation(level: level, seconds: input.seconds,
                                                     bytes: bytes, complexity: input.complexity))
            }
            guard let fitted = RateModel.fit(observations) else {
                throw TranscodeError.unsupportedSource("试编失败")
            }
            model = fitted
            if bestFit != nil, probes.count >= Self.maxProbeRounds { break }
            let planned: Int
            switch RatePlanner.plan(chunks: [input], budget: budget, model: model,
                                    maxBytesPerSecond: maxBytesPerSecond) {
            case .levels(let levels):
                planned = levels[0]
            case .infeasible:
                if bestFit != nil { break search }
                // The prediction can be far off this far from the probes: measure the floor
                // before giving up (it is the output if it fits after all).
                if let floor = probes[RatePlanner.minLevel] { throw tooSmall(floor.bytes) }
                planned = RatePlanner.minLevel
            }
            let next = min(planned, (lowestMiss ?? .max) - RatePlanner.step)
            guard next > (bestFit ?? RatePlanner.minLevel - RatePlanner.step) else { break }
            level = next
        }
        // Without a fit the search only stops once the floor level itself has missed.
        guard let best = bestFit, let chosen = probes[best] else {
            throw tooSmall(probes[RatePlanner.minLevel]?.bytes ?? 0)
        }
        for (other, probe) in probes where other != best { scratch.remove(probe.url) }
        let predicted = input.seconds * model.bytesPerSecond(level: best, complexity: input.complexity)
        return (EncodedChunk(url: chosen.url, level: best, bytes: chosen.bytes, predictedBytes: predicted), model)
    }

    /// Margin on the missing video bytes in the size suggested by `budgetTooSmall`.
    static let suggestionMargin = 1.03

    /// Target size (MiB) whose video budget holds `videoBytes` with `suggestionMargin` to spare on
    /// what's missing. `BitrateBudget` takes 1 % of the target as container overhead (the rest of
    /// what it subtracts doesn't depend on the target), so each extra video byte costs 1/0.99.
    static func minimumMB(needing videoBytes: Int64, videoBudget: Int64, targetBytes: Int64) -> Int {
        let missing = Double(max(videoBytes - videoBudget, 0)) * suggestionMargin / 0.99
        return Int(((Double(targetBytes) + missing) / 1_048_576).rounded(.up))
    }

    /// Duration-weighted mean of the planned levels, on the even grid; the floor when infeasible.
    private static func plannedLevel(_ outcome: RatePlanner.Outcome, inputs: [ChunkPlanInput]) -> Int {
        guard case .levels(let levels) = outcome, !levels.isEmpty else { return RatePlanner.minLevel }
        let seconds = inputs.reduce(0) { $0 + $1.seconds }
        guard seconds > 0 else { return levels[0] }
        let mean = zip(levels, inputs).reduce(0) { $0 + Double($1.0) * $1.1.seconds } / seconds
        return Int(2 * (mean / 2).rounded())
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
