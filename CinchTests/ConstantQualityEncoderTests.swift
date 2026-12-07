import XCTest
@testable import Cinch

final class ConstantQualityEncoderTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cq-encoder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    // MARK: - Fake

    /// Writes n = seconds × exp(0.15·level) × k × (1 + noise) bytes, where k is 1.6 in the last third
    /// of the source and noise is a deterministic ±5 % per (startFrame, level). `rate` replaces
    /// exp(0.15·level)·k·(1 + noise) with a custom bytes-per-second curve.
    private final class FakeChunkRunner: ChunkEncoding, @unchecked Sendable {
        struct Call: Hashable { let chunk: EncodeChunk; let level: Int }

        let frameRate: Double
        let totalFrames: Int
        /// Calls on these chunks are probes; everything else is a real chunk.
        let probeWindows: Set<EncodeChunk>
        /// Multiplier applied once, to the first encode of the last chunk.
        let lastChunkSpike: Double
        /// Real (non-probe) encode index at which to throw `CancellationError` after writing part of the output.
        let cancelAtRealCall: Int?
        /// Multiplier on every real (non-probe) encode: the probes underestimate the cost.
        let realMultiplier: Double
        /// k = 1 everywhere and no noise, so the fitted model is exact.
        let uniform: Bool
        let rate: (@Sendable (Int) -> Double)?
        /// The first re-encode of a chunk returns the same size as its first encode (VideoToolbox
        /// gives byte-identical streams for some adjacent levels, e.g. 48 and 50).
        let firstRetakeUnchanged: Bool

        private let lock = NSLock()
        private var recorded: [(call: Call, bytes: Int64)] = []
        private var spiked = false

        init(frameRate: Double, totalFrames: Int, probeWindows: [EncodeChunk],
             lastChunkSpike: Double = 1, cancelAtRealCall: Int? = nil,
             realMultiplier: Double = 1, uniform: Bool = false, rate: (@Sendable (Int) -> Double)? = nil,
             firstRetakeUnchanged: Bool = false) {
            self.firstRetakeUnchanged = firstRetakeUnchanged
            self.frameRate = frameRate
            self.totalFrames = totalFrames
            self.probeWindows = Set(probeWindows)
            self.lastChunkSpike = lastChunkSpike
            self.cancelAtRealCall = cancelAtRealCall
            self.realMultiplier = realMultiplier
            self.uniform = uniform
            self.rate = rate
        }

        var calls: [Call] { lock.withLock { recorded.map(\.call) } }
        /// Every encode, probes included, with the bytes it wrote.
        var log: [(call: Call, bytes: Int64)] { lock.withLock { recorded } }
        var realCalls: [Call] { calls.filter { !probeWindows.contains($0.chunk) } }
        /// Bytes returned by each real encode, in call order.
        var realBytes: [Int64] {
            lock.withLock { recorded.filter { !probeWindows.contains($0.call.chunk) }.map(\.bytes) }
        }

        func encode(chunk: EncodeChunk, level: Int, job: TranscodeJob, output: URL,
                    progress: @Sendable @escaping (ChunkProgress) -> Void) async throws -> Int64 {
            let isProbe = probeWindows.contains(chunk)
            let (realIndex, spike, earlier): (Int, Double, [Int64]) = lock.withLock {
                var spike = 1.0
                if chunk.isLast, !spiked, lastChunkSpike != 1 {
                    spiked = true
                    spike = lastChunkSpike
                }
                let real = recorded.filter { !probeWindows.contains($0.call.chunk) }
                return (real.count, spike, real.filter { $0.call.chunk == chunk }.map(\.bytes))
            }
            let k = !uniform && Double(chunk.startFrame) >= Double(totalFrames) * 2 / 3 ? 1.6 : 1
            let noise = uniform ? 0 : Self.noise(chunk.startFrame, level)
            let bytesPerSecond = rate?(level) ?? exp(0.15 * Double(level)) * k * (1 + noise)
            let seconds = Double(chunk.frameCount) / frameRate
            var n = Int64(seconds * bytesPerSecond * spike * (isProbe ? 1 : realMultiplier))
            if !isProbe, firstRetakeUnchanged, earlier.count == 1 { n = earlier[0] }
            lock.withLock { recorded.append((Call(chunk: chunk, level: level), n)) }
            if !isProbe, let cancelAt = cancelAtRealCall, realIndex == cancelAt {
                FileManager.default.createFile(atPath: output.path, contents: Data(count: 100))
                throw CancellationError()
            }
            progress(Self.halfway(chunk, frameRate: frameRate))
            FileManager.default.createFile(atPath: output.path, contents: Data(count: Int(n)))
            progress(ChunkProgress(fraction: 1))
            return n
        }

        /// What ffmpeg reports halfway through `chunk`: an fps unique to the chunk, and the time.
        static func halfway(_ chunk: EncodeChunk, frameRate: Double) -> ChunkProgress {
            ChunkProgress(fraction: 0.5, fps: Double(1000 + chunk.startFrame),
                          seconds: Double(chunk.frameCount) / frameRate / 2)
        }

        /// Deterministic value in [-0.05, 0.05].
        static func noise(_ startFrame: Int, _ level: Int) -> Double {
            var x = UInt64(truncatingIfNeeded: startFrame &* 1000 &+ level) &+ 0x9E37_79B9_7F4A_7C15
            x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
            x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
            x ^= x >> 31
            return (Double(x % 10_001) / 10_000 - 0.5) * 0.1
        }
    }

    // MARK: - Fixtures

    private let fps = 24.0
    private let width = 640, height = 360

    private func makeJob(duration: Double, targetSizeMB: Int = 5000) -> TranscodeJob {
        let video = VideoStream(
            codec: "hevc", width: width, height: height, frameRate: fps, bitDepth: 10,
            pixelFormat: "yuv420p10le", colorPrimaries: nil, colorTransfer: nil,
            colorSpace: nil, hdr10Metadata: nil
        )
        // fileSize large so the source-bitrate cap never binds.
        let metadata = MediaMetadata(
            duration: duration, fileSize: 1 << 50, container: "matroska", video: video,
            audioTracks: [], subtitleTracks: [], chapters: []
        )
        let file = MediaFile(url: URL(fileURLWithPath: "/in.mkv"), metadata: metadata, state: .ready)
        return TranscodeJob(input: file, outputURL: dir.appendingPathComponent("out.mp4"),
                            targetSizeMB: targetSizeMB)
    }

    /// Flat complexity, scene cuts every 30 s: the model can't see the harder last third.
    private func makeBudget(duration: Double, videoBytes: Double, sceneCuts: Bool = true) -> EncodeBudget {
        let bitrate = Int((videoBytes * 8 / duration).rounded())
        let curve = BitrateCurve(
            avgBitrate: bitrate,
            segments: [BitrateSegment(start: 0, end: duration, bitrate: bitrate)],
            vbvMaxrate: bitrate * 2, vbvBufsize: bitrate * 2
        )
        let samples = (0..<Int(duration)).map { ComplexitySample(timestamp: Double($0), complexity: 0.5) }
        let cuts = sceneCuts ? stride(from: 30.0, to: duration, by: 30).map { $0 } : []
        let complexity = ComplexityCurve(samples: samples, sceneChanges: cuts,
                                         avgComplexity: 0.5, peakComplexity: 0.5)
        return EncodeBudget(curve: curve, complexity: complexity)
    }

    /// Budget for which a uniform level-60 encode of the fake fits exactly.
    private func level60Bytes(duration: Double) -> Double {
        duration * exp(0.15 * 60) * (2.0 / 3 + 1.6 / 3)
    }

    private func probeWindows(duration: Double) -> [EncodeChunk] {
        ProbeSampler.windows(totalFrames: Int(duration * fps), frameRate: fps)
    }

    private func fileSize(_ url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func scratchFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("cinch-") }
    }

    private func setUpRun(duration: Double, budgetBytes: Double? = nil, targetSizeMB: Int = 5000,
                          spike: Double = 1, cancelAt: Int? = nil,
                          realMultiplier: Double = 1, uniform: Bool = false,
                          rate: (@Sendable (Int) -> Double)? = nil, firstRetakeUnchanged: Bool = false,
                          sceneCuts: Bool = true)
        -> (FakeChunkRunner, TranscodeJob, EncodeBudget) {
        let fake = FakeChunkRunner(frameRate: fps, totalFrames: Int(duration * fps),
                                   probeWindows: probeWindows(duration: duration),
                                   lastChunkSpike: spike, cancelAtRealCall: cancelAt,
                                   realMultiplier: realMultiplier, uniform: uniform, rate: rate,
                                   firstRetakeUnchanged: firstRetakeUnchanged)
        let budget = makeBudget(duration: duration, videoBytes: budgetBytes ?? level60Bytes(duration: duration),
                                sceneCuts: sceneCuts)
        return (fake, makeJob(duration: duration, targetSizeMB: targetSizeMB), budget)
    }

    // MARK: - Tests

    func testClosedLoopLandsWithinBudget() async throws {
        let (fake, job, budget) = setUpRun(duration: 1800)
        let url = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { _ in }
        XCTAssertEqual(url, dir.appendingPathComponent("cinch-\(job.id.uuidString).hevc"))
        let size = try fileSize(url)
        XCTAssertLessThanOrEqual(Double(size), Double(budget.videoBytes) * 1.003)
        XCTAssertGreaterThanOrEqual(Double(size), Double(budget.videoBytes) * 0.97)
        XCTAssertEqual(try scratchFiles(), [url.lastPathComponent], "only the concatenated output remains")
    }

    func testAdjacentChunksDifferByAtMostOneStep() async throws {
        let (fake, job, budget) = setUpRun(duration: 1800)
        _ = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { _ in }
        // The closed-loop pass, in source order (the one-off tail retake comes after it).
        let chunks = ChunkPlanner.chunks(totalFrames: Int(1800 * fps), frameRate: fps,
                                         sceneChanges: budget.complexity.sceneChanges)
        let firstPass = fake.realCalls.prefix(chunks.count)
        XCTAssertEqual(firstPass.map(\.chunk), chunks)
        let levels = firstPass.map(\.level)
        XCTAssertGreaterThan(levels.count, 30)
        for (a, b) in zip(levels, levels.dropFirst()) {
            XCTAssertLessThanOrEqual(abs(a - b), RatePlanner.step, "\(levels)")
        }
    }

    func testProbesRunFirstAtTwoLevels() async throws {
        let (fake, job, budget) = setUpRun(duration: 1800)
        _ = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { _ in }
        let windows = probeWindows(duration: 1800)
        let bpp = (Double(budget.videoBytes) * 8 / 1800) / (Double(width * height) * fps)
        let q0 = RatePlanner.initialProbeLevel(bitsPerPixel: bpp)
        let expected = windows.flatMap { [FakeChunkRunner.Call(chunk: $0, level: q0),
                                          FakeChunkRunner.Call(chunk: $0, level: q0 + 2)] }
        XCTAssertEqual(Array(fake.calls.prefix(expected.count)), expected)
        XCTAssertEqual(fake.realCalls.first?.chunk.startFrame, 0)
    }

    func testProgressCountsProbesAndChunks() async throws {
        let (fake, job, budget) = setUpRun(duration: 300)
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var values: [EncodeProgress] = []
        }
        let box = Box()
        _ = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { p in box.lock.withLock { box.values.append(p) } }
        let values = box.lock.withLock { box.values }
        XCTAssertTrue(values.allSatisfy { $0.pass == 1 })
        let fractions = values.map(\.fraction)
        XCTAssertEqual(fractions, fractions.sorted(), "monotonic")
        XCTAssertEqual(fractions.last ?? 0, 1, accuracy: 1e-9)
        // Every probe round is reserved up front; after probing the fraction is
        // all-rounds probe frames / (all-rounds probe frames + total frames).
        let probeFrames = Double(ConstantQualityEncoder.maxProbeRounds
            * 2 * probeWindows(duration: 300).reduce(0) { $0 + $1.frameCount })
        XCTAssertTrue(fractions.contains { abs($0 - probeFrames / (probeFrames + 300 * fps)) < 1e-9 })
    }

    private final class ProgressLog: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [EncodeProgress] = []
        func append(_ p: EncodeProgress) { lock.withLock { stored.append(p) } }
        var values: [EncodeProgress] { lock.withLock { stored } }
    }

    private func sourceTime(halfwayThrough chunk: EncodeChunk) -> String {
        FFmpegProgressParser.formatTime(Double(chunk.startFrame) / fps
            + FakeChunkRunner.halfway(chunk, frameRate: fps).seconds!)
    }

    /// The row shows "fps  timecode / duration" as the legacy encoder did: each chunk's ffmpeg
    /// speed, and its time mapped back to the source. Probe windows jump around the source, so
    /// they show their speed only.
    func testProgressCarriesChunkSpeedAndSourceTime() async throws {
        let (fake, job, budget) = setUpRun(duration: 300)
        let log = ProgressLog()
        _ = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget, progress: log.append)
        let values = log.values
        let windows = Set(probeWindows(duration: 300))
        let chunks = ChunkPlanner.chunks(totalFrames: Int(300 * fps), frameRate: fps,
                                         sceneChanges: budget.complexity.sceneChanges)
        XCTAssertGreaterThan(chunks.count, 1, "precondition: several chunks")
        for chunk in chunks {
            XCTAssertTrue(values.contains { $0.fps == Double(1000 + chunk.startFrame)
                && $0.timeCode == sourceTime(halfwayThrough: chunk) }, "chunk at \(chunk.startFrame)")
        }
        let firstChunkUpdate = try XCTUnwrap(values.firstIndex { $0.fps == 1000 && $0.timeCode != nil })
        let probing = values[..<firstChunkUpdate]
        XCTAssertTrue(probing.allSatisfy { $0.timeCode == nil }, "no timecode while probing windows")
        XCTAssertTrue(windows.allSatisfy { w in probing.contains { $0.fps == Double(1000 + w.startFrame) } })
        XCTAssertTrue(values[firstChunkUpdate...].allSatisfy { $0.fps != nil && $0.timeCode != nil },
                      "the line stays up between chunks")
    }

    func testWholeClipProgressCarriesSpeedAndTime() async throws {
        let (fake, job, budget, _, chunk) = try shortClipRun(probeOffset: 2)
        let log = ProgressLog()
        _ = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget, progress: log.append)
        XCTAssertTrue(log.values.contains { $0.fps == 1000 && $0.timeCode == sourceTime(halfwayThrough: chunk) })
    }

    func testInfeasibleBudgetThrowsBeforeEncoding() async throws {
        let duration = 600.0
        let level46 = duration * exp(0.15 * 46) * 1.2
        let target = 10
        let (fake, job, budget) = setUpRun(duration: duration, budgetBytes: level46 / 20, targetSizeMB: target)
        do {
            _ = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
                .encode(job: job, budget: budget) { _ in }
            XCTFail("expected budgetTooSmall")
        } catch TranscodeError.budgetTooSmall(let minimumMB) {
            XCTAssertGreaterThan(minimumMB, target)
        }
        XCTAssertEqual(fake.realCalls, [], "only probe windows were encoded")
        XCTAssertLessThanOrEqual(fake.calls.count,
                                 ConstantQualityEncoder.maxProbeRounds * 2 * probeWindows(duration: duration).count)
        XCTAssertEqual(try scratchFiles(), [])
    }

    func testOvershootAtFloorLevelThrowsBudgetTooSmall() async throws {
        // The model (exact for the probes) says level 46 fits with 1 % to spare; real chunks cost 3×.
        let duration = 600.0
        let budgetBytes = duration * exp(0.15 * 46) * 1.01
        let target = 5
        let (fake, job, budget) = setUpRun(duration: duration, budgetBytes: budgetBytes, targetSizeMB: target,
                                           realMultiplier: 3, uniform: true)
        do {
            _ = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
                .encode(job: job, budget: budget) { _ in }
            XCTFail("expected budgetTooSmall")
        } catch TranscodeError.budgetTooSmall(let minimumMB) {
            XCTAssertFalse(fake.realCalls.isEmpty, "chunk 0 was feasible, so real chunks were encoded")
            XCTAssertTrue(fake.realCalls.allSatisfy { $0.level == RatePlanner.minLevel })
            let used = fake.realBytes.reduce(0, +)
            XCTAssertEqual(minimumMB, expectedMinimumMB(needing: used, budget: budget, targetMB: target))
            XCTAssertGreaterThan(minimumMB, target)
        }
        XCTAssertEqual(try scratchFiles(), [], "no chunk files and no partial output left")
    }

    /// Mirrors a real VideoToolbox run (120 s noisy HDR10, 2 chunks): the rate curve is twice as
    /// steep at the probed levels (68/70) as where the budget lands (~52), so a model fitted at
    /// 68/70 under-predicts the chunks by ~1.4x.
    func testConvexRateCurveLandsWithinBudget() async throws {
        let unit = 71_600.0
        let rate: @Sendable (Int) -> Double = { level in
            let d = Double(level - 60)
            return unit * exp(level >= 60 ? 0.09 * d : 0.045 * d)
        }
        let duration = 120.0
        let budgetBytes = duration * rate(52)
        let (fake, job, budget) = setUpRun(duration: duration, budgetBytes: budgetBytes, uniform: true,
                                           rate: rate, sceneCuts: false)
        let bpp = (Double(budget.videoBytes) * 8 / duration) / (Double(width * height) * fps)
        XCTAssertEqual(RatePlanner.initialProbeLevel(bitsPerPixel: bpp), 68, "precondition: probes start high")

        let url = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { _ in }
        let size = Double(try fileSize(url))
        XCTAssertLessThanOrEqual(size, Double(budget.videoBytes) * 1.003)
        XCTAssertGreaterThanOrEqual(size, Double(budget.videoBytes) * 0.9, "budget badly under-used")
        let probeLevels = Set(fake.calls.filter { !fake.realCalls.contains($0) }.map(\.level))
        XCTAssertTrue(probeLevels.contains { $0 <= 56 }, "re-probed near the planned level: \(probeLevels.sorted())")
        XCTAssertEqual(try scratchFiles(), [url.lastPathComponent])
    }

    /// A re-encode one step lower can save nothing (VideoToolbox gave byte-identical streams at
    /// 48 and 50); the tail rounds must keep going instead of returning an over-budget stream.
    func testTailRoundsRepeatUntilWithinBudget() async throws {
        let (fake, job, budget) = setUpRun(duration: 600, spike: 1.6, firstRetakeUnchanged: true)
        do {
            let url = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
                .encode(job: job, budget: budget) { _ in }
            XCTAssertLessThanOrEqual(Double(try fileSize(url)), Double(budget.videoBytes) * 1.003)
            XCTAssertEqual(try scratchFiles(), [url.lastPathComponent])
        } catch TranscodeError.budgetTooSmall {
            XCTAssertEqual(try scratchFiles(), [])
        }
        let chunks = ChunkPlanner.chunks(totalFrames: Int(600 * fps), frameRate: fps,
                                         sceneChanges: budget.complexity.sceneChanges)
        XCTAssertGreaterThan(fake.realCalls.count, chunks.count + 1, "more than one retake")
    }

    /// A uniform-cost short clip (a single chunk, probed whole) with a budget for exactly `level`
    /// (the next step doesn't fit), where the first probe level q0 is `level + offset`.
    private func shortClipRun(probeOffset: Int, budgetScale: Double = 1.001)
        throws -> (FakeChunkRunner, TranscodeJob, EncodeBudget, level: Int, chunk: EncodeChunk) {
        let duration = 20.0
        let level = try XCTUnwrap(stride(from: RatePlanner.minLevel, through: RatePlanner.maxLevel, by: 2).first { level in
            let bytes = duration * exp(0.15 * Double(level)) * 1.001
            let bpp = (bytes * 8 / duration) / (Double(width * height) * fps)
            return RatePlanner.initialProbeLevel(bitsPerPixel: bpp) == level + probeOffset
        }, "no level where q0 = level + \(probeOffset)")
        let (fake, job, budget) = setUpRun(duration: duration,
                                           budgetBytes: duration * exp(0.15 * Double(level)) * budgetScale,
                                           uniform: true)
        let chunk = try XCTUnwrap(ChunkPlanner.chunks(totalFrames: Int(duration * fps), frameRate: fps,
                                                      sceneChanges: []).first)
        XCTAssertTrue(chunk.isLast, "precondition: one chunk, probed with the real chunk")
        return (fake, job, budget, level, chunk)
    }

    private func call(_ chunk: EncodeChunk, _ level: Int) -> FakeChunkRunner.Call {
        FakeChunkRunner.Call(chunk: chunk, level: level)
    }

    /// The target plus the missing video bytes with 3 % margin, grossed up for the 1 % container
    /// overhead `BitrateBudget` takes off the target, in whole MiB rounded up.
    private func expectedMinimumMB(needing bytes: Int64, budget: EncodeBudget, targetMB: Int) -> Int {
        let missing = Double(bytes - budget.videoBytes) * 1.03 / 0.99
        return Int(((Double(targetMB) * 1_048_576 + missing) / 1_048_576).rounded(.up))
    }

    /// q0 fits and q0 + 2 is predicted (default slope, ×1.4) not to: one encode, and it is the output.
    func testWholeClipFittingFirstProbeIsTheOnlyEncode() async throws {
        let (fake, job, budget, level, chunk) = try shortClipRun(probeOffset: 0)
        let url = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { _ in }
        XCTAssertEqual(fake.calls, [call(chunk, level)])
        XCTAssertEqual(try fileSize(url), fake.log.first?.bytes)
        XCTAssertEqual(try scratchFiles(), [url.lastPathComponent])
    }

    /// The fake's real step (×1.35) is below the default slope's ×1.4, so from one step under the
    /// budget's level, q0 + 2 is predicted over and q0 is kept although the next level would fit.
    func testWholeClipFirstProbeKeptWhenNextStepPredictedOver() async throws {
        let (fake, job, budget, level, chunk) = try shortClipRun(probeOffset: -2)
        let url = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { _ in }
        XCTAssertEqual(fake.calls, [call(chunk, level - 2)])
        XCTAssertEqual(try fileSize(url), fake.log.first?.bytes)
        XCTAssertEqual(try scratchFiles(), [url.lastPathComponent])
    }

    /// q0 is over the budget: the next lower level is probed and becomes the output.
    func testWholeClipOverBudgetProbesLowerLevel() async throws {
        let (fake, job, budget, level, chunk) = try shortClipRun(probeOffset: 2)
        let url = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { _ in }
        XCTAssertEqual(fake.calls, [call(chunk, level + 2), call(chunk, level)])
        XCTAssertGreaterThan(Double(fake.log[0].bytes), Double(budget.videoBytes) * 1.003, "precondition: q0 over")
        XCTAssertEqual(try fileSize(url), fake.log.last?.bytes)
        XCTAssertLessThanOrEqual(Double(try fileSize(url)), Double(budget.videoBytes) * 1.003)
        XCTAssertEqual(try scratchFiles(), [url.lastPathComponent], "the over-budget probe is deleted")
    }

    /// q0 is well under the budget (q0 + 2 predicted to fit): higher levels are probed, and the
    /// highest that fits is the output.
    func testWholeClipWellUnderBudgetProbesHigherLevel() async throws {
        let (fake, job, budget, level, chunk) = try shortClipRun(probeOffset: -4)
        let url = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { _ in }
        XCTAssertEqual(fake.calls, [call(chunk, level - 4), call(chunk, level - 2), call(chunk, level)])
        XCTAssertEqual(try fileSize(url), fake.log.last?.bytes)
        XCTAssertLessThanOrEqual(Double(try fileSize(url)), Double(budget.videoBytes) * 1.003)
        XCTAssertEqual(try scratchFiles(), [url.lastPathComponent], "the lower probes are deleted")
    }

    /// 45 s is one chunk but longer than the probe sampler's whole-clip limit (24 s): it is still
    /// probed with the chunk itself, never with 4 s windows, and the output is one of those encodes.
    func testSingleChunkClipLongerThanProbeLimitIsProbedWhole() async throws {
        let duration = 45.0
        let (fake, job, budget) = setUpRun(duration: duration)
        let chunks = ChunkPlanner.chunks(totalFrames: Int(duration * fps), frameRate: fps,
                                         sceneChanges: budget.complexity.sceneChanges)
        XCTAssertEqual(chunks.count, 1, "precondition: one chunk")
        XCTAssertNotEqual(probeWindows(duration: duration).first?.frameCount, chunks[0].frameCount,
                          "precondition: the sampler would use windows")
        let url = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { _ in }
        XCTAssertEqual(Set(fake.calls.map(\.chunk)), [chunks[0]], "every encode is the chunk itself")
        XCTAssertLessThanOrEqual(fake.calls.count, ConstantQualityEncoder.maxProbeRounds)
        let size = try fileSize(url)
        XCTAssertTrue(fake.log.contains { $0.bytes == size }, "the output is one of the encodes")
        XCTAssertLessThanOrEqual(Double(size), Double(budget.videoBytes) * 1.003)
        XCTAssertEqual(try scratchFiles(), [url.lastPathComponent])
    }

    /// The model (default slope after one probe) says even the floor can't fit: the floor is
    /// encoded anyway, and the suggested size comes from its real bytes, not the prediction.
    func testWholeClipBelowFloorThrowsBudgetTooSmallFromMeasuredFloor() async throws {
        let (fake, job, budget, level, chunk) = try shortClipRun(probeOffset: 2, budgetScale: 0.05)
        do {
            _ = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
                .encode(job: job, budget: budget) { _ in }
            XCTFail("expected budgetTooSmall")
        } catch TranscodeError.budgetTooSmall(let minimumMB) {
            let floorBytes = try XCTUnwrap(fake.log.last?.bytes)
            XCTAssertEqual(minimumMB, expectedMinimumMB(needing: floorBytes, budget: budget,
                                                        targetMB: job.targetSizeMB))
        }
        XCTAssertEqual(fake.calls, [call(chunk, level + 2), call(chunk, RatePlanner.minLevel)])
        XCTAssertEqual(try scratchFiles(), [])
    }

    /// The real curve is steeper than the default slope, so after the first probe the model
    /// wrongly says the floor can't fit. The floor encode fits and is the output.
    func testWholeClipFloorThatFitsDespitePredictionIsTheOutput() async throws {
        let duration = 20.0
        let rate: @Sendable (Int) -> Double = { exp(0.2 * Double($0)) }
        let (fake, job, budget) = setUpRun(duration: duration, budgetBytes: duration * rate(46) * 1.001,
                                           uniform: true, rate: rate)
        let chunk = try XCTUnwrap(ChunkPlanner.chunks(totalFrames: Int(duration * fps), frameRate: fps,
                                                      sceneChanges: []).first)
        let bpp = (Double(budget.videoBytes) * 8 / duration) / (Double(width * height) * fps)
        let q0 = RatePlanner.initialProbeLevel(bitsPerPixel: bpp)
        let predictedFloor = duration * rate(q0) / pow(1.4, Double(q0 - RatePlanner.minLevel) / 2)
        XCTAssertGreaterThan(predictedFloor, Double(budget.videoBytes), "precondition: floor predicted over")

        let url = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { _ in }
        XCTAssertEqual(fake.calls, [call(chunk, q0), call(chunk, RatePlanner.minLevel)])
        XCTAssertEqual(try fileSize(url), fake.log.last?.bytes)
        XCTAssertEqual(try scratchFiles(), [url.lastPathComponent])
    }

    func testSuggestedMinimumFormula() {
        let mib: Int64 = 1_048_576
        // 3 MiB missing → 3 × 1.03 / 0.99 = 3.12 MiB on top of the 10 MiB target → 14.
        XCTAssertEqual(ConstantQualityEncoder.minimumMB(needing: 12 * mib, videoBudget: 9 * mib,
                                                         targetBytes: 10 * mib), 14)
        // 1000 MiB missing → 1040.4 MiB more.
        XCTAssertEqual(ConstantQualityEncoder.minimumMB(needing: 4960 * mib, videoBudget: 3960 * mib,
                                                         targetBytes: 4000 * mib), 5041)
    }

    /// Retrying at the suggested size leaves the video budget room for the bytes that were missing.
    func testSuggestedMinimumLeavesRoomUnderBitrateBudget() {
        for (duration, targetMB, missing) in [(20.0, 8, 300_000.0), (7200.0, 4000, 900_000_000.0),
                                              (45.0, 16, 1.0)] {
            let videoBytes = { (mb: Int) in
                BitrateBudget.compute(duration: duration, targetSizeMB: mb, complexityCurve: .empty,
                                      audioPlan: [], subtitlePlan: .defaultPlan, textSubtitleCount: 0,
                                      measuredTrackBytes: 2_000_000).totalVideoBits / 8
            }
            let budget = videoBytes(targetMB)
            let needed = budget + Int64(missing)
            let suggested = ConstantQualityEncoder.minimumMB(needing: needed, videoBudget: budget,
                                                              targetBytes: Int64(targetMB) * 1_048_576)
            XCTAssertGreaterThanOrEqual(Double(videoBytes(suggested)), Double(budget) + missing * 1.02,
                                        "\(duration) s, \(targetMB) MB")
            XCTAssertLessThanOrEqual(Double(videoBytes(suggested - 1)), Double(budget) + missing * 1.03,
                                     "not more than one MiB beyond the margin")
        }
    }

    func testWholeClipProbeFilesRemovedOnCancel() async throws {
        let (fake, job, budget, _, _) = try shortClipRun(probeOffset: 2)
        let task = Task { [dir] in
            try await ConstantQualityEncoder(runner: fake, tempDirectory: dir!)
                .encode(job: job, budget: budget) { p in
                    if p.fraction > 0.2 { withUnsafeCurrentTask { $0?.cancel() } }
                }
        }
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
        }
        XCTAssertEqual(fake.calls.count, 1, "cancelled after the first (over-budget) probe, before the next")
        XCTAssertEqual(try scratchFiles(), [])
    }

    func testTailCorrectionReencodesLastChunks() async throws {
        let (fake, job, budget) = setUpRun(duration: 600, spike: 1.3)
        let url = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
            .encode(job: job, budget: budget) { _ in }
        let lastCalls = fake.realCalls.filter(\.chunk.isLast)
        XCTAssertEqual(lastCalls.count, 2, "last chunk encoded, then re-encoded")
        if lastCalls.count == 2 { XCTAssertLessThan(lastCalls[1].level, lastCalls[0].level) }
        XCTAssertLessThanOrEqual(Double(try fileSize(url)), Double(budget.videoBytes) * 1.003)
        XCTAssertEqual(try scratchFiles(), [url.lastPathComponent])
    }

    func testTempFilesRemovedOnCancel() async throws {
        let (fake, job, budget) = setUpRun(duration: 600, cancelAt: 3)
        do {
            _ = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
                .encode(job: job, budget: budget) { _ in }
            XCTFail("expected cancellation")
        } catch is CancellationError {
        }
        XCTAssertEqual(fake.realCalls.count, 4)
        XCTAssertEqual(try scratchFiles(), [])
    }

    func testZeroDurationIsRejected() async throws {
        let (fake, _, budget) = setUpRun(duration: 600)
        let job = makeJob(duration: 0)
        do {
            _ = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
                .encode(job: job, budget: budget) { _ in }
            XCTFail("expected unsupportedSource")
        } catch TranscodeError.unsupportedSource {
        }
        XCTAssertEqual(fake.calls, [])
    }
}
