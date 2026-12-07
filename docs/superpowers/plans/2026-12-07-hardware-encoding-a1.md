# 硬件编码引擎 A1：分块恒定画质 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 快速档从"平均码率"改为"分块恒定画质 + Cinch 自己的闭环码率控制"。目标是用满体积预算，同体积下画面更清楚。复杂度分析改用硬件解码。

**Architecture:**
- 全片切成 20–60 秒的块，块边界尽量放在场景切换处。每块单独调用一次 ffmpeg `hevc_videotoolbox -q:v <档位>` 编码。
- 编码前先做试编采样，拟合"档位 → 码率"模型。
- 规划器给每块选档位；每编完一块，用实际字节修正模型，再重新规划剩下的块。
- 全部编完后如果超预算，只重编最后几块。
- 各块的 Annex-B 原始流按顺序拼接，再写回 HDR10 SEI。之后的封装、体积检查流程都不变。
- 新编码器出错时，回退到旧的平均码率编码器。

**Tech Stack:** Swift 6（严格并发），XCTest，内置 ffmpeg（`Cinch/Resources/ffmpeg`），xcodegen。

**Spec:** `docs/superpowers/specs/2026-12-07-hardware-encoding-engine-design.md`

**范围说明：** 这份计划只覆盖设计第 8 节的第 1 步（评估基准）和第 2 步（A1），另外加上"复杂度分析改用硬件解码"。以下几项各自另写计划：分析与编码并行（A2）、多引擎（A3）、动态元数据（A4）、B。

## Global Constraints

**平台与工具**
- macOS 15.0+，只支持 Apple Silicon。`SWIFT_VERSION 6.0`，`SWIFT_STRICT_CONCURRENCY: complete`。
- 不使用私有 API。只用 ffmpeg 已有的参数和 VideoToolbox 的公开接口。
- 界面和错误文案用中文。
- 新增 Swift 文件后要先运行 `xcodegen generate -q`，否则不会参与编译。

**测试与提交**
- 测试命令：`xcodebuild -project Cinch.xcodeproj -scheme Cinch -configuration Debug -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO test`。用 `-only-testing:CinchTests/<Class>` 可以只跑一部分。
- 提交信息末尾加一行 `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`。

**画质档位与编码参数**
- 画质档位就是 ffmpeg 的 `-q:v` 整数值，对应 VideoToolbox 的 Quality = 档位/100。
  - 网格步长 2，范围 46…72。上下限是根据验证数据定的初值，Task 10 用评估结果复核。
- 编码参数必须包含 `-q:v <档位> -prio_speed 0 -g <round(4×帧率)>`。ffmpeg 默认 `-g 12`，会损失约 0.3 分。
- 解码方式不变，仍用软件解码。实测硬件零拷贝解码对编码速度没有影响（9.37 s 对 9.65 s），所以不改。这里偏离了设计 5.4，原因就是这个实测结果。

**分块与拼接**
- 块的起始位置用 `-ss (startFrame − 0.5)/帧率`，第一块用 0。帧数用 `-frames:v`，最后一块不加 `-frames:v`。
  - 实测在 23.976 帧/秒下，分块编码后拼接和整段编码逐帧一致：959 帧对 959 帧，逐帧 PSNR 最低 57 dB。
- 字幕烧录时，`subtitles` 滤镜前后要加时间偏移：`setpts=PTS+<ss>/TB,subtitles=…,setpts=PTS-<ss>/TB`。
  - 实测：加偏移后逐帧一致（最低 56.9 dB）；不加偏移，最低 27 dB；用 `-copyts`，最低 18 dB。两种都不能用。

**体积目标**
- 视频体积不超过预算 × 1.003（编码器内部）；整个文件仍按 `TranscodeSession.sizeTolerance = 1.005` 检查。
- 预算够用时，体积力争达到目标的 97% 以上。这一条只作为评估目标，代码里不强制。

## Review Focus

以下这些情况，各个任务的主要测试不会自然覆盖到，但用户最容易遇到。每一条都在负责的任务里加了专门的测试：

1. **非整数帧率和可变帧率**（23.976、29.97、手机录的 VFR 视频）：分块拼接后的帧数要和整段编码相同，音画保持同步。→ Task 7 `testChunkedMatchesSingleRunAt23976` 和 `testChunkedMatchesSingleRunForVFR`
2. **片源起始时间不为 0**（有些 MKV/MP4 的视频从 1.5 秒开始）：分块定位要以视频起点为准，不能错位。→ Task 7 `testChunkedMatchesSingleRunWithStartOffset`
3. **字幕跨块显示**（一条字幕正好跨过块边界）：位置和时间不错位。→ Task 7 `testBurnInAcrossChunkBoundary`
4. **8-bit SDR 片源**（H.264 1080p）：要能正常输出 10-bit HEVC，可以播放。→ Task 9 `testFastTierSDR8Bit`
5. **体积目标太小**：编码前报错，告诉用户大约至少需要多少 MB；不能编出一个超标的文件，也不能卡住。→ Task 8 `testInfeasibleBudgetThrowsBeforeEncoding`

---

### Task 1: 评估基准脚本

**Files:**
- Create: `Scripts/eval/score.sh`
- Create: `Scripts/eval/cinch-run.swift`
- Create: `Scripts/eval/build-runner.sh`
- Create: `Scripts/eval/make-clips.sh`

**Interfaces:**
- Produces: 以下几个命令。Task 10 会用到它们。
  - `Scripts/eval/build-runner.sh <out-binary>`：把 `Cinch/Core`、`Cinch/Models`、`Cinch/Application` 和 `cinch-run.swift` 用 `swiftc -O -swift-version 6` 编译成命令行程序。
  - `<runner> <input> <fast|legacy|precise> <targetMB> <out.mp4>`：跑完整的 `TranscodeSession`，最后一行打印 `RESULT seconds=<s> bytes=<n>`。
    - `fast` 用 `MainViewModel.defaultSession(for: .fast)` 里的编码器；Task 9 之后就是新编码器。
    - `legacy` 固定用 `VideoToolboxFFmpegEncoder()`。
    - 运行时要设置环境变量 `CINCH_FFMPEG_DIR` 指向 `Cinch/Resources`。
  - `Scripts/eval/score.sh <ref> <encoded>...`：每个文件输出一行 CSV：`file,kbps,frames,xpsnr_y,ssim,detail_ratio,yavg_diff`。
  - `Scripts/eval/make-clips.sh <outdir>`：从用户提供的两集片源切出 VQ-A、VQ-B 两段。

- [ ] **Step 1: 写 `score.sh`**

  - XPSNR 和 SSIM 都按帧序号对齐：`[0:v]setpts=N/(<fps>*TB)[a];[1:v]setpts=N/(<fps>*TB)[b];[a][b]xpsnr`，加上 `-fps_mode passthrough`。`<fps>` 用 ffprobe 读参考文件的 `r_frame_rate`。
  - `detail_ratio`：对输出和参考分别计算"Y 通道减去 `gblur=sigma=2` 后的平均绝对值"，即 `split[a][b];[b]gblur=sigma=2[c];[a][c]blend=all_mode=difference,signalstats` 的 YAVG 全片均值，再算输出除以参考。
    - 这里是全帧计算。设计里写的是"纹理遮罩区域"，遮罩版留到 B 的计划，因为那时才有遮罩。
  - `yavg_diff`：输出的全片平均 YAVG 减去参考的。
  - `kbps` 和 `frames` 用 ffprobe 读取。

- [ ] **Step 2: 写 `cinch-run.swift` 和 `build-runner.sh`**

  - 流程：Probe → 构造 `MediaFile` 和 `TranscodeJob`（音轨和字幕用默认规划）→ `TranscodeSession(encoder:).run`。
  - 结束后打印 `RESULT seconds=… bytes=…`。

- [ ] **Step 3: 写 `make-clips.sh`**

  - 输入是两个文件路径参数：E01 和 E03 的 mp4。
  - 两段都只取视频流，`-c copy -tag:v hvc1 -an -sn`：
    - `clipA.mp4`：E01，`-ss 708.70834 -t 22`；
    - `clipB.mp4`：E03，`-ss 1761.5417 -t 22`。
  - 两个起点都正好落在关键帧上，所以切出来是 530 帧，开头不需要裁剪。

- [ ] **Step 4: 验证**

  Run:
  ```bash
  Scripts/eval/make-clips.sh /tmp/cinch-eval "<E01.mp4>" "<E03.mp4>"
  Scripts/eval/build-runner.sh /tmp/cinch-eval/run
  CINCH_FFMPEG_DIR=$PWD/Cinch/Resources /tmp/cinch-eval/run /tmp/cinch-eval/clipA.mp4 legacy 8 /tmp/cinch-eval/legacyA.mp4
  Scripts/eval/score.sh /tmp/cinch-eval/clipA.mp4 /tmp/cinch-eval/legacyA.mp4
  ```

  Expected：
  - runner 打印 `RESULT seconds=… bytes=…`，bytes 约 7.4 MB。
  - score 输出一行，kbps 约 2690，xpsnr_y 约 41.2，yavg_diff 的绝对值 < 0.5。

- [ ] **Step 5: Commit**

  ```bash
  git add Scripts/eval
  git commit -m "Add encoding evaluation scripts"
  ```

---

### Task 2: 复杂度分析改用硬件解码

**Files:**
- Modify: `Cinch/Core/Analysis/PreAnalyzer.swift`（`scan` 和参数构造）
- Modify: `Cinch/Application/TranscodeSession.swift`（`FFmpegComplexityScanner` 要把 `VideoStream` 传进去）
- Test: `CinchTests/PreAnalyzerTests.swift`

**Interfaces:**
- Produces:
  - `PreAnalyzer.scanArguments(url: URL, video: VideoStream?, hardware: Bool) -> [String]`
  - `PreAnalyzer.scan(url:duration:video:sceneThreshold:ffmpegURL:onProgress:)`：新增 `video: VideoStream?` 参数。先用 hardware 参数跑；如果抛出 `TranscodeError.ffmpegFailed`，就用 software 参数再跑一次。
  - `ComplexityScanning.scan(url:duration:video:onProgress:)`：协议方法新增 `video` 参数，测试里的 mock 要同步更新。

- [ ] **Step 1: 写失败的测试**

  ```swift
  func testHardwareScanArguments() {
      let v = VideoStream(codec: "hevc", width: 3840, height: 1608, frameRate: 24, bitDepth: 10,
                          pixelFormat: "yuv420p10le", colorPrimaries: nil, colorTransfer: nil,
                          colorSpace: nil, hdr10Metadata: nil)
      let args = PreAnalyzer.scanArguments(url: URL(fileURLWithPath: "/x.mkv"), video: v, hardware: true)
      XCTAssertEqual(Array(args.prefix(6)), ["-nostdin", "-hide_banner", "-hwaccel", "videotoolbox",
                                             "-hwaccel_output_format", "videotoolbox_vld"])
      let vf = args[args.firstIndex(of: "-vf")! + 1]
      XCTAssertTrue(vf.hasPrefix("setpts=PTS-STARTPTS,scale_vt=w=640:h=268,hwdownload,format=p010le,fps=4,format=yuv420p,scdet"))
  }
  func testSoftwareScanArgumentsUnchanged() {
      let args = PreAnalyzer.scanArguments(url: URL(fileURLWithPath: "/x.mkv"), video: nil, hardware: false)
      XCTAssertFalse(args.contains("-hwaccel"))
      XCTAssertTrue(args.contains("setpts=PTS-STARTPTS,fps=4,scale=640:-2,format=yuv420p,scdet,signalstats,entropy,metadata=mode=print:file=-"))
  }
  func testHardwareScanFindsCut() async throws {
      // Generate 5 s of testsrc2 followed by 5 s of smptebars (8-bit H.264, 640x360, 24 fps);
      // skip when ffmpeg is missing.
      // Expect: hardware scan returns ~10 samples, and sceneChanges contains one value in 4.75...5.25.
  }
  ```

  - 高度的算法：`round(640 × H / W)` 再取偶数（1608/3840 × 640 = 268）。
  - 8-bit 片源用 `format=nv12`。

- [ ] **Step 2: Run，确认测试失败**

  Run: `… test -only-testing:CinchTests/PreAnalyzerTests`
  Expected: FAIL（`scanArguments` 还不存在）

- [ ] **Step 3: 实现 `scanArguments`，并给 `scan` 加上回退逻辑**

  - 两套参数都用现有的 metadata 输出格式，`parseMetadataLog` 不改。
  - 回退前要清空日志文件。

- [ ] **Step 4: Run，确认测试通过，全量测试也通过**

- [ ] **Step 5: Commit**：`Analyze complexity on hardware-decoded frames`

---

### Task 3: EncodeBudget 与 Encoder 协议改签名

**Files:**
- Create: `Cinch/Models/EncodeBudget.swift`
- Modify:
  - `Cinch/Core/Encoder/EncoderProtocol.swift`
  - `Cinch/Core/Encoder/SoftwareEncoder.swift`
  - `Cinch/Core/Encoder/VideoToolboxFFmpegEncoder.swift`
  - `Cinch/Application/TranscodeSession.swift`
- Delete:
  - `Cinch/Core/Encoder/HardwareEncoder.swift`
  - `Cinch/Core/Encoder/VTSession.swift`

  这两个是没有使用的旧脚手架。`SegmentLookup` 和它的测试保留。
- Test: `CinchTests/SizeAndScratchTests.swift`；mock 更新在 `CinchTests/MainViewModelTests.swift:140` 和 `CinchTests/TranscodeQueueTests.swift:98,110`

**Interfaces:**
- Produces:
  ```swift
  struct EncodeBudget: Hashable, Sendable {
      let curve: BitrateCurve
      let complexity: ComplexityCurve
      var videoBytes: Int64 { curve.totalVideoBits / 8 }
      func scaled(by factor: Double) -> EncodeBudget   // curve.scaled(by:), same complexity
  }
  protocol Encoder: Sendable {
      static var totalPasses: Int { get }
      func encode(job: TranscodeJob, budget: EncodeBudget,
                  progress: @Sendable @escaping (EncodeProgress) -> Void) async throws -> URL
  }
  ```
- 旧编码器里原来用 `curve` 的地方，一律改为 `budget.curve`。
- `TranscodeSession.runStages`：把 `complexity` 和 `budget` 组合成 `EncodeBudget` 传给编码器。体积超标后的校正改用 `EncodeBudget.scaled(by:)`，校正系数仍然由 `correctedCurve` 算出。

- [ ] **Step 1: 写失败的测试**

  ```swift
  func testEncodeBudgetScalesCurveAndKeepsComplexity() {
      let curve = BitrateCurve(avgBitrate: 8_000_000,
                               segments: [BitrateSegment(start: 0, end: 10, bitrate: 8_000_000)],
                               vbvMaxrate: 16_000_000, vbvBufsize: 28_800_000)
      let b = EncodeBudget(curve: curve, complexity: .empty)
      XCTAssertEqual(b.videoBytes, 10_000_000)
      XCTAssertEqual(b.scaled(by: 0.5).videoBytes, 5_000_000)
      XCTAssertEqual(b.scaled(by: 0.5).complexity, .empty)
  }
  ```

- [ ] **Step 2: Run，确认测试失败**

- [ ] **Step 3: 实现 `EncodeBudget`，修改协议和所有调用方，删除脚手架，然后运行 `xcodegen generate -q`**

- [ ] **Step 4: 全量测试通过**

- [ ] **Step 5: Commit**：`Pass an EncodeBudget (curve + complexity) to encoders`

---

### Task 4: 分块与试编采样位置

**Files:**
- Create: `Cinch/Core/RateControl/ChunkPlanner.swift`
- Create: `Cinch/Core/RateControl/ProbeSampler.swift`
- Test: `CinchTests/ChunkPlannerTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct EncodeChunk: Hashable, Sendable {
      let startFrame: Int
      let frameCount: Int      // estimated for the last chunk
      let isLast: Bool         // last chunk runs to the end of the source (no -frames:v)
  }
  enum ChunkPlanner {
      static func chunks(totalFrames: Int, frameRate: Double, sceneChanges: [TimeInterval],
                         minSeconds: Double = 20, maxSeconds: Double = 60) -> [EncodeChunk]
      /// Mean complexity of curve samples inside the chunk; curve average if none; 1 if the curve is empty.
      static func complexity(of chunk: EncodeChunk, frameRate: Double, curve: ComplexityCurve) -> Double
  }
  enum ProbeSampler {
      static let windowSeconds = 4.0
      /// Each window is encoded at two levels before the real encode.
      static func windows(totalFrames: Int, frameRate: Double) -> [EncodeChunk]   // isLast == false
  }
  ```

- **分块规则**
  - 场景切换的时间换算成帧号 `round(t×fps)`，只保留严格位于 (0, totalFrames) 之间的。
  - 剩余部分不超过 `maxSeconds` 时，剩下的整段就是最后一块。
  - 否则取 [起点+⌈min×fps⌉, 起点+⌊max×fps⌋] 范围内的第一个切点作为块结尾；范围内没有切点，就在最大长度处切。
  - 切完后剩余不足 ⌈min/2×fps⌉ 帧时，把它并进当前块，作为最后一块。
- **采样规则**
  - 时长 ≤ 24 秒：整段作为一个窗口。
  - 否则窗口数 = clamp(round(时长×0.03/4), 3, 40)，每个窗口 round(4×fps) 帧。
  - 第 i 个窗口的中心在 (i+0.5)/n × totalFrames，起点 clamp 到 [0, totalFrames−窗口帧数]。

- [ ] **Step 1: 写失败的测试**

  ```swift
  func testNoCutsSplitsAtMax() {
      let c = ChunkPlanner.chunks(totalFrames: 3600, frameRate: 24, sceneChanges: [])   // 150 s
      XCTAssertEqual(c.map(\.startFrame), [0, 1440, 2880])
      XCTAssertEqual(c.map(\.frameCount), [1440, 1440, 720])
      XCTAssertEqual(c.map(\.isLast), [false, false, true])
  }
  func testCutsPreferred() {
      let c = ChunkPlanner.chunks(totalFrames: 3600, frameRate: 24, sceneChanges: [5, 25, 50, 70])
      XCTAssertEqual(c.map(\.startFrame), [0, 600, 1200, 1680, 3120])   // 1680→3120: no cut within 20–60 s
  }
  func testShortVideoIsOneChunk() {
      let c = ChunkPlanner.chunks(totalFrames: 530, frameRate: 24, sceneChanges: [10])
      XCTAssertEqual(c, [EncodeChunk(startFrame: 0, frameCount: 530, isLast: true)])
  }
  func testTinyRemainderMerged() {
      let c = ChunkPlanner.chunks(totalFrames: 1440 + 200, frameRate: 24, sceneChanges: [])
      XCTAssertEqual(c, [EncodeChunk(startFrame: 0, frameCount: 1640, isLast: true)])
  }
  func testProbeWindowsShortClipIsWhole() {
      XCTAssertEqual(ProbeSampler.windows(totalFrames: 530, frameRate: 24),
                     [EncodeChunk(startFrame: 0, frameCount: 530, isLast: false)])
  }
  func testProbeWindowsTwoHourFilm() {
      let w = ProbeSampler.windows(totalFrames: 172_800, frameRate: 24)
      XCTAssertEqual(w.count, 40)
      XCTAssertTrue(w.allSatisfy { $0.frameCount == 96 })
      XCTAssertEqual(w.first?.startFrame, 2112)   // center 2160 − 48
  }
  func testProbeWindowsFiveMinutesHasThree() {
      XCTAssertEqual(ProbeSampler.windows(totalFrames: 7200, frameRate: 24).count, 3)
  }
  func testChunkComplexityAveragesSamplesInside() { /* samples at 0,1,2,3 s = 0.2,0.4,0.6,0.8; chunk frames 24..<72 → 0.5 */ }
  ```

  `testTinyRemainderMerged` 的推算：剩余 1640 帧 > 1440 帧，所以要切；第一块在第 1440 帧结束，剩下的 200 帧少于 240 帧，于是并进第一块。

- [ ] **Step 2: Run，确认测试失败**
- [ ] **Step 3: 实现**
- [ ] **Step 4: Run，确认测试通过**
- [ ] **Step 5: Commit**：`Plan encode chunks and probe windows`

---

### Task 5: 码率模型

**Files:**
- Create: `Cinch/Core/RateControl/RateModel.swift`
- Test: `CinchTests/RateModelTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct ProbeObservation: Hashable, Sendable {
      let level: Int; let seconds: Double; let bytes: Int64; let complexity: Double
  }
  struct RateModel: Hashable, Sendable {
      let intercept: Double            // ln(bytes/s) at level 0 and reference complexity
      let slope: Double                // d ln(bytes/s) per level unit
      let referenceComplexity: Double
      static let defaultSlope = log(1.4) / 2
      static let slopeRange = (log(1.05) / 2)...(log(3.0) / 2)
      static let complexityExponent = 1.0
      static func fit(_ observations: [ProbeObservation]) -> RateModel?   // nil when empty
      func bytesPerSecond(level: Int, complexity: Double) -> Double
  }
  ```

- **拟合方法**
  - 参考复杂度 cRef = 观测复杂度的平均值；平均值 ≤ 0 时取 1。
  - 每个观测：y = ln(bytes/seconds) − β·ln(c/cRef)，x = level。复杂度 ≤ 0 的观测按 cRef 处理。
  - 对 (x, y) 做普通最小二乘。所有观测的 x 都相同时，斜率用默认值，截距 = 平均 y − 斜率 × 平均 x。
  - 斜率最后 clamp 到 `slopeRange`。
- **预测**：bytesPerSecond = exp(截距 + 斜率×level) × (c/cRef)^β。

- [ ] **Step 1: 写失败的测试**

  ```swift
  func testFitRecoversExactModel() {
      // bytes/s = exp(10 + 0.15·level) · (c/0.5); levels 60/62, complexities 0.3/0.7
      let obs = [(60, 0.3), (62, 0.3), (60, 0.7), (62, 0.7)].map { l, c in
          ProbeObservation(level: l, seconds: 4,
                           bytes: Int64((4 * exp(10 + 0.15 * Double(l)) * c / 0.5).rounded()), complexity: c)
      }
      let m = RateModel.fit(obs)!
      XCTAssertEqual(m.slope, 0.15, accuracy: 1e-6)
      XCTAssertEqual(m.bytesPerSecond(level: 64, complexity: 0.5), exp(10 + 0.15 * 64), accuracy: exp(10 + 0.15 * 64) * 1e-6)
  }
  func testSingleLevelUsesDefaultSlope() {
      let m = RateModel.fit([ProbeObservation(level: 60, seconds: 2, bytes: 1_000_000, complexity: 0.5)])!
      XCTAssertEqual(m.slope, RateModel.defaultSlope, accuracy: 1e-12)
      XCTAssertEqual(m.bytesPerSecond(level: 60, complexity: 0.5), 500_000, accuracy: 1)
  }
  func testSlopeClamped() { /* levels 60/62 with bytes ×100 → slope == slopeRange.upperBound */ }
  func testEmptyIsNil() { XCTAssertNil(RateModel.fit([])) }
  ```

- [ ] **Step 2: Run，确认测试失败**
- [ ] **Step 3: 实现**
- [ ] **Step 4: Run，确认测试通过**
- [ ] **Step 5: Commit**：`Fit a level-to-bitrate model from probe encodes`

---

### Task 6: 码率规划器

**Files:**
- Create: `Cinch/Core/RateControl/RatePlanner.swift`
- Test: `CinchTests/RatePlannerTests.swift`

**Interfaces:**
- Consumes: Task 5 的 `RateModel`
- Produces:
  ```swift
  struct ChunkPlanInput: Hashable, Sendable { let seconds: Double; let complexity: Double }
  enum RatePlanner {
      static let minLevel = 46, maxLevel = 72, step = 2
      enum Outcome: Hashable, Sendable { case levels([Int]); case infeasible(minimumBytes: Int64) }
      static func plan(chunks: [ChunkPlanInput], budget: Int64, model: RateModel,
                       correction: Double = 1, maxBytesPerSecond: Double = .infinity,
                       previousLevel: Int? = nil) -> Outcome
      /// chunk index → lowered level, walking back from the last chunk.
      static func tailCorrection(levels: [Int], actualBytes: [Int64], excess: Int64,
                                 model: RateModel) -> [Int: Int]
      /// Even level to probe first; probes use this and this + step.
      static func initialProbeLevel(bitsPerPixel: Double) -> Int
  }
  ```

- **`plan` 算法**（全部在偶数档位网格上进行，预测值 = seconds × bytesPerSecond × correction）：
  1. **每块的档位上限** cap_i：不超过 72，且预测码率不超过 `maxBytesPerSecond` 的最高档；如果连 46 档都超过 `maxBytesPerSecond`，cap_i 取 46。
  2. **可行性**：全部块用 46 档的预测总和超过预算时，返回 `infeasible(minimumBytes: ⌈这个总和⌉)`。
  3. **统一档位**：找最高的统一档位 L，使所有块按 min(L, cap_i) 编码的预测总和不超过预算。
  4. **升档**：剩余预算按"升一档的代价"从小到大分配，每块最多升一档（+2），且不能超过 cap_i。代价相同时，序号小的块优先。
  5. **衔接上一块**：如果给了 previousLevel，把 levels[0] clamp 到 [previous−2, previous+2]，同时不超出 [46, cap_0]。
- **`tailCorrection`**：从最后一块往前，把每块降一档（已经是 46 档的跳过）。每块的预计节省 = actual_i × (1 − exp(−2×slope))。累计节省 ≥ 1.2 × excess 时停止。
- **`initialProbeLevel`**：clamp(偶数取整(60 + 2·ln(bpp/0.015)/ln(1.4)), 50, 68)。

- [ ] **Step 1: 写失败的测试**

  测试统一用一个已知模型：`model = RateModel(intercept: 0, slope: 0.15, referenceComplexity: 1)`，即 bytes/s = exp(0.15·L)。

  ```swift
  func pred(_ l: Int, _ s: Double = 10, _ c: Double = 1) -> Double { s * exp(0.15 * Double(l)) * c }

  func testExactBudgetGivesUniformLevel() {
      let chunks = Array(repeating: ChunkPlanInput(seconds: 10, complexity: 1), count: 4)
      XCTAssertEqual(RatePlanner.plan(chunks: chunks, budget: Int64(4 * pred(60)) + 1, model: model),
                     .levels([60, 60, 60, 60]))
  }
  func testCheapestChunksUpgradedFirst() {
      let chunks = [1.0, 0.5, 1.0, 0.5].map { ChunkPlanInput(seconds: 10, complexity: $0) }
      let base = [1.0, 0.5, 1.0, 0.5].reduce(0) { $0 + pred(60, 10, $1) }
      let upgradeHalf = pred(62, 10, 0.5) - pred(60, 10, 0.5)
      let budget = Int64(base + 2 * upgradeHalf) + 1
      XCTAssertEqual(RatePlanner.plan(chunks: chunks, budget: budget, model: model), .levels([60, 62, 60, 62]))
  }
  func testInfeasibleReportsMinimum() {
      let chunks = [ChunkPlanInput(seconds: 10, complexity: 1)]
      XCTAssertEqual(RatePlanner.plan(chunks: chunks, budget: 10, model: model),
                     .infeasible(minimumBytes: Int64(pred(46).rounded(.up))))
  }
  func testHugeBudgetStopsAtMax() {
      XCTAssertEqual(RatePlanner.plan(chunks: [ChunkPlanInput(seconds: 10, complexity: 1)],
                                      budget: .max / 2, model: model), .levels([72]))
  }
  func testSourceBitrateCap() {
      let cap = exp(0.15 * 64) + 1   // level 64 fits, 66 doesn't
      XCTAssertEqual(RatePlanner.plan(chunks: [ChunkPlanInput(seconds: 10, complexity: 1)],
                                      budget: .max / 2, model: model, maxBytesPerSecond: cap), .levels([64]))
  }
  func testCorrectionLowersLevels() { /* budget = 2·pred(60); correction 1.5 → levels below 60 */ }
  func testPreviousLevelLimitsJump() {
      XCTAssertEqual(RatePlanner.plan(chunks: [ChunkPlanInput(seconds: 10, complexity: 1)],
                                      budget: .max / 2, model: model, previousLevel: 60), .levels([62]))
  }
  func testTailCorrectionWalksBack() {
      let saving = 1 - exp(-0.3)                       // one step at slope 0.15
      let r = RatePlanner.tailCorrection(levels: [60, 60, 46, 60], actualBytes: [100, 100, 100, 100],
                                         excess: Int64((100 * saving * 1.5 / 1.2).rounded(.down)), model: model)
      XCTAssertEqual(r, [3: 58, 1: 58])               // skips index 2 (already at 46)
  }
  func testInitialProbeLevel() {
      XCTAssertEqual(RatePlanner.initialProbeLevel(bitsPerPixel: 0.015), 60)
      XCTAssertEqual(RatePlanner.initialProbeLevel(bitsPerPixel: 0.015 * 1.96), 64)
      XCTAssertEqual(RatePlanner.initialProbeLevel(bitsPerPixel: 0.0001), 50)
      XCTAssertEqual(RatePlanner.initialProbeLevel(bitsPerPixel: 10), 68)
  }
  ```

- [ ] **Step 2: Run，确认测试失败**
- [ ] **Step 3: 实现**
- [ ] **Step 4: Run，确认测试通过**
- [ ] **Step 5: Commit**：`Plan per-chunk quality levels against the size budget`

---

### Task 7: 单块编码参数与 ffmpeg 执行

**Files:**
- Create: `Cinch/Core/Encoder/ChunkEncoding.swift`
- Modify:
  - `Cinch/Core/Encoder/VideoFilterBuilder.swift`：新增 `timeOffset` 参数
  - `Cinch/Core/Encoder/VideoToolboxFFmpegEncoder.swift`：把颜色参数提成 `static func colorArguments(video: VideoStream?) -> [String]`，旧的 `buildArguments` 也改用它
- Test:
  - `CinchTests/ChunkArgumentsTests.swift`
  - `CinchTests/ChunkedEncodeIntegrationTests.swift`（需要内置 ffmpeg，没有时用 `XCTSkip` 跳过，写法同 `EndToEndTranscodeTests`）

**Interfaces:**
- Consumes: Task 4 的 `EncodeChunk`
- Produces:
  ```swift
  protocol ChunkEncoding: Sendable {
      /// Encodes `chunk` of `job`'s source at `level` into raw HEVC at `output`; returns bytes written.
      func encode(chunk: EncodeChunk, level: Int, job: TranscodeJob, output: URL,
                  progress: @Sendable @escaping (Double) -> Void) async throws -> Int64
  }
  struct FFmpegChunkEncoder: ChunkEncoding {
      init(ffmpegURL: URL? = nil)
      static func arguments(job: TranscodeJob, chunk: EncodeChunk, level: Int,
                            filter: String?, output: URL) -> [String]
      static func seekSeconds(startFrame: Int, frameRate: Double) -> Double   // 0 or (start − 0.5)/fps
  }
  // VideoFilterBuilder.filterChain(subtitlePlan:scaleFilter:pixelFormat:video:timeOffset: TimeInterval = 0)
  ```

- **参数顺序**：
  - `-y -hide_banner`
  - `[-ss <seek, %.6f>]`：只在 seek > 0 时加
  - `-i <src> -map 0:v:0`
  - `[-frames:v <count>]`：只在 `!isLast` 时加
  - `-c:v hevc_videotoolbox -pix_fmt p010le -profile:v main10 -q:v <level> -prio_speed 0 -tag:v hvc1 -allow_sw 0 -g <round(4×fps)>`
  - `-fps_mode cfr -r <fps>`
  - `colorArguments`
  - `[-vf <filter>]`
  - `-an -sn -f hevc <out>`
- **字幕时间偏移**：`timeOffset > 0` 且需要烧录字幕时，在 `subtitles=…` 前后分别加 `setpts=PTS+<off>/TB,` 和 `,setpts=PTS-<off>/TB`。其中 `<off>` 用 `%.6f` 格式，取值等于 `seekSeconds`。
- **`FFmpegChunkEncoder.encode`**：
  - 用 `VideoFilterBuilder.filterChain(…, timeOffset: seekSeconds(...))` 生成滤镜，传入的缩放滤镜和像素格式与旧编码器相同。
  - 跑完后返回输出文件大小；临时字幕文件的清理方式与旧编码器相同。
  - 进度按块内比例上报：用 `FFmpegProgressParser`，总时长 = frameCount/fps。

- [ ] **Step 1: 写失败的参数测试**

  ```swift
  func testMiddleChunkArguments() {
      let args = FFmpegChunkEncoder.arguments(job: job(fps: 24000.0/1001), chunk:
          EncodeChunk(startFrame: 300, frameCount: 400, isLast: false), level: 62, filter: nil,
          output: URL(fileURLWithPath: "/o.hevc"))
      XCTAssertEqual(args[args.firstIndex(of: "-ss")! + 1], "12.491646")   // (300 − 0.5)·1001/24000
      XCTAssertEqual(args[args.firstIndex(of: "-frames:v")! + 1], "400")
      XCTAssertEqual(args[args.firstIndex(of: "-q:v")! + 1], "62")
      XCTAssertEqual(args[args.firstIndex(of: "-prio_speed")! + 1], "0")
      XCTAssertEqual(args[args.firstIndex(of: "-g")! + 1], "96")
      XCTAssertFalse(args.contains("-b:v"))
  }
  func testFirstAndLastChunkOmitSeekAndFrames() { /* startFrame 0 → no -ss; isLast → no -frames:v */ }
  func testSubtitleFilterGetsOffset() {
      let chain = VideoFilterBuilder.filterChain(subtitlePlan: burnPlan(srt), scaleFilter: nil,
                                                 pixelFormat: "p010le", video: nil, timeOffset: 12.491646)!
      XCTAssertTrue(chain.filter.hasPrefix("setpts=PTS+12.491646/TB,subtitles=filename="))
      XCTAssertTrue(chain.filter.contains(",setpts=PTS-12.491646/TB,format=p010le"))
  }
  ```

- [ ] **Step 2: 写失败的集成测试**

  每个测试都按同样的方式比较：
  - 生成 40 秒的 `testsrc2`（1280×720，x265 ultrafast，10-bit，`keyint=96`）作为片源。
  - 分别做整段编码（单次运行旧格式参数，`-q:v 80`）和三块编码（块起点为第 0、300、700 帧），把三块拼接起来。
  - 断言：两者解码后的帧数相等；`psnr` 滤镜的逐帧最小值 > 50。

  四个测试：
  - `testChunkedMatchesSingleRunAt23976`：帧率 24000/1001。
  - `testChunkedMatchesSingleRunForVFR`：片源用 `setpts='N/(24*TB)+0.004*sin(N)'` 生成，保存为 MKV。
  - `testChunkedMatchesSingleRunWithStartOffset`：片源用 `-output_ts_offset 1.5`。
  - `testBurnInAcrossChunkBoundary`：两边都烧录同一份 SRT，字幕分别在 13–15 s 和 29–31 s（第二条跨过第 700 帧的块边界），比较方式和上面一样。

- [ ] **Step 3: Run，确认测试失败**
- [ ] **Step 4: 实现**
- [ ] **Step 5: Run，确认测试通过，全量测试也通过**
- [ ] **Step 6: Commit**：`Encode frame-exact chunks with constant quality`

---

### Task 8: ConstantQualityEncoder（试编 → 规划 → 闭环 → 尾部校正 → 拼接）

**Files:**
- Create: `Cinch/Core/Encoder/ConstantQualityEncoder.swift`
- Modify:
  - `Cinch/Models/TranscodeError.swift`：新增 `case budgetTooSmall(minimumMB: Int)`
  - `Cinch/UI/FileRowView.swift:337` 附近、`Cinch/Application/Notifier.swift:44` 附近：新增文案 `"目标体积太小：至少需要约 \(mb) MB，或降低分辨率"`
  - `Cinch/Core/Encoder/VideoToolboxFFmpegEncoder.swift`：`restoreHDR10Metadata` 改为 internal，供新编码器复用
- Test: `CinchTests/ConstantQualityEncoderTests.swift`

**Interfaces:**
- Consumes:
  - `ChunkPlanner`、`ProbeSampler`（Task 4）
  - `RateModel`、`ProbeObservation`（Task 5）
  - `RatePlanner`、`ChunkPlanInput`（Task 6）
  - `ChunkEncoding`（Task 7）
  - `EncodeBudget`（Task 3）
- Produces:
  ```swift
  final class ConstantQualityEncoder: Encoder, @unchecked Sendable {
      static let totalPasses = 1
      init(runner: any ChunkEncoding = FFmpegChunkEncoder(),
           tempDirectory: URL = FileManager.default.temporaryDirectory)
  }
  ```

**流程**（`fps` = `metadata.video.frameRate`，`totalFrames` = ⌊duration×fps⌋）：

1. **试编**
   - 窗口来自 `ProbeSampler.windows`。
   - 起始档位 q0 = `initialProbeLevel(bpp)`，其中 bpp = (videoBytes×8/duration)/(width×height×fps)，用源分辨率计算。
   - 每个窗口分别用 q0 和 q0+2 编一次，得到 `ProbeObservation`，复杂度用 `ChunkPlanner.complexity` 计算。用完即删除试编文件。
   - 用 `RateModel.fit` 拟合模型。
2. **分块**：`ChunkPlanner.chunks(totalFrames:frameRate:sceneChanges:)`，场景切换来自 `budget.complexity.sceneChanges`。
3. **逐块闭环**：对第 i 块：
   - 剩余预算 = videoBytes − 已用字节。
   - correction = clamp(已完成块的实际字节 ÷ 它们的预测字节, 0.5, 2)；还没有完成的块时取 1。
   - 用以下参数调用 `RatePlanner.plan`：
     - 剩下的块；
     - `maxBytesPerSecond` = 0.9 × fileSize / duration；
     - `previousLevel` = 上一块的档位。
   - 得到的 levels[0] 就是本块档位。
   - 如果第 0 块就返回 `infeasible(minimumBytes: m)`：抛出 `budgetTooSmall(minimumMB: ceil((m + 目标字节 − videoBytes) / 1 MiB))`，此时还没有编码任何正式块。目标字节 = `targetSizeMB × 1 MiB`。
   - 如果是后面的块返回 infeasible：本块用 46 档，继续往下编。
4. **尾部校正**
   - 已用字节 > videoBytes × 1.003 时，调用 `tailCorrection(excess: 已用字节 − videoBytes)`，把返回的块按新档位重编，替换原来的块文件。
   - 尾部校正只做一轮。之后如果整个文件还是超标，由 `TranscodeSession` 现有的校正负责：用缩小后的预算再整片编一次。
5. **拼接**：按块的顺序把文件内容追加到 `cinch-<job.id>.hevc`。有 HDR10 元数据时，调用 `restoreHDR10Metadata`。
6. **清理与进度**
   - 无论成功、失败还是取消，所有临时块文件都要删除。
   - 进度 fraction = (试编已完成帧数 + 正式编码已完成帧数) / (试编总帧数 + totalFrames)，pass 始终是 1。

- [ ] **Step 1: 写失败的测试**

  用 `FakeChunkRunner` 代替真实的 ffmpeg：
  - 它往输出文件写入 n 个字节，n = 帧数/fps × exp(0.15·level) × k(chunk) × (1 + 噪声)。
  - k 取决于块在片中的位置：后 1/3 是前面的 1.6 倍，用来模拟片尾更复杂的情况。噪声是固定种子的 ±5%。
  - 它记录每次调用的 (chunk, level)。

  ```swift
  func testClosedLoopLandsWithinBudget() async throws {
      // 1800 s @ 24 fps, scene cuts every 30 s, budget chosen so the uniform plan would be level ~60
      let url = try await ConstantQualityEncoder(runner: fake, tempDirectory: dir)
          .encode(job: job, budget: budget) { _ in }
      let size = try fileSize(url)
      XCTAssertLessThanOrEqual(Double(size), Double(budget.videoBytes) * 1.003)
      XCTAssertGreaterThanOrEqual(Double(size), Double(budget.videoBytes) * 0.97)
  }
  func testAdjacentChunksDifferByAtMostOneStep() { /* from fake.calls, real chunks only: |Δlevel| ≤ 2 */ }
  func testProbesRunFirstAtTwoLevels() { /* first 2·windows calls are probe windows at q0 and q0+2 */ }
  func testInfeasibleBudgetThrowsBeforeEncoding() async {
      // budget far below 46-level cost → throws .budgetTooSmall(minimumMB: > targetSizeMB);
      // fake.calls contains probe windows only
  }
  func testTailCorrectionReencodesLastChunks() { /* fake returns 1.3× on the last chunk once → that chunk re-encoded at a lower level; final ≤ 1.003× */ }
  func testTempFilesRemovedOnCancel() { /* fake throws CancellationError on chunk 3 → no cinch-* chunk files left in dir */ }
  ```

- [ ] **Step 2: Run，确认测试失败**
- [ ] **Step 3: 实现编码器、新错误类型和两处文案**

  `switch` 都是穷举的，漏改的地方编译器会报出来。

- [ ] **Step 4: Run，确认测试通过，全量测试也通过**
- [ ] **Step 5: Commit**：`Constant-quality encoder with closed-loop chunk planning`

---

### Task 9: 回退包装、接入快速档与端到端测试

**Files:**
- Create: `Cinch/Core/Encoder/FallbackEncoder.swift`
- Modify: `Cinch/UI/MainViewModel.swift:29-31`（`defaultSession`）
- Test:
  - `CinchTests/FallbackEncoderTests.swift`
  - `CinchTests/EndToEndTranscodeTests.swift`

**Interfaces:**
- Consumes: `ConstantQualityEncoder`（Task 8）、`VideoToolboxFFmpegEncoder`
- Produces:
  ```swift
  struct FallbackEncoder: Encoder {
      static let totalPasses = 1
      let primary: any Encoder
      let fallback: any Encoder
  }
  // MainViewModel.defaultSession(for: .fast) → TranscodeSession(encoder:
  //     FallbackEncoder(primary: ConstantQualityEncoder(), fallback: VideoToolboxFFmpegEncoder()))
  ```
- 回退规则：
  - `TranscodeError.cancelled`、`CancellationError` 和 `.budgetTooSmall` 原样抛出，不回退。
  - 其他错误：先把错误写入 `FFmpegLogWriter` 的日志目录，然后用 `fallback` 以同一个 budget 重新编码。

- [ ] **Step 1: 写失败的测试**

  ```swift
  func testFallsBackOnFFmpegFailure() async throws { /* primary throws .ffmpegFailed → fallback called once, its URL returned */ }
  func testDoesNotFallBackOnCancel() async { /* primary throws .cancelled → rethrown, fallback not called */ }
  func testDoesNotFallBackOnBudgetTooSmall() async { /* rethrown */ }
  ```

  在 `EndToEndTranscodeTests` 里新增两个测试：
  - `testFastTierConstantQualityHDR10`：用现有的 `makeHDR10Clip(seconds: 30)` 生成片源，在 testsrc2 上叠加 `noise=alls=20:allf=t`，让码率不会被 72 档的上限卡住；目标 6 MB。断言：
    - `assertPlayableHDRMP4` 通过；
    - 输出不超过 6 MB × 1.005，且至少有 6 MB × 0.9。
  - `testFastTierSDR8Bit`：H.264 8-bit 1920×1080、24 fps、10 秒；目标 4 MB。断言：
    - 输出可以播放，是 10-bit，标签为 `hvc1`；
    - 输出不超过 4 MB × 1.005。

  如果 0.9 的下限因为合成片源太简单而达不到，可以调整噪声强度或目标体积，但不能放宽这个下限。

- [ ] **Step 2: Run，确认测试失败**
- [ ] **Step 3: 实现 `FallbackEncoder`，修改 `defaultSession`**
- [ ] **Step 4: 全量测试通过**
- [ ] **Step 5: Commit**：`Use the constant-quality encoder for the fast tier`

---

### Task 10: 实测验收与参数复核

**Files:**
- Modify: `CHANGELOG.md`（新增 `[Unreleased]` 条目；发版仍然等用户说"发布"才做）
- Possibly modify: `Cinch/Core/RateControl/RatePlanner.swift`（只调 `minLevel` / `maxLevel` 这两个常量）

**Interfaces:**
- Consumes: Task 1 的脚本，以及 Task 9 之后的 `fast` 编码器

- [ ] **Step 1: 构建 runner，按 Task 1 Step 3 准备好 clipA 和 clipB**

- [ ] **Step 2: 两个片段、两个目标体积（8 MB、14 MB），分别用 `legacy` 和 `fast` 各跑一次，再用 `score.sh` 打分**

  验收标准（数值依据是设计第 3 节和 5.9 节）：
  - **体积上限**：`fast` 的输出不超过 目标 × 1.005。
  - **体积下限**：`fast` 的输出不低于 目标 × 0.97。只有一种例外：runner 日志显示有块被 72 档或源码率上限卡住。
  - **画质**：同一目标体积下，`fast` 的 xpsnr_y 比 `legacy` 至少高 0.8；14 MB 这一档，在 legacy 码率用不满时，至少高 1.5。
  - **亮度**：|yavg_diff| < 0.5，也就是亮度和颜色不变。
  - **速度**：`fast` 的耗时不超过 `legacy` × 1.15。试编开销在 22 秒的短片里占比偏大，所以这里放宽到 1.15 倍。

- [ ] **Step 3: 复核档位上下限**

  在 clipA 上用 `-q:v` 44、46、70、72、74 各编一次，打分：
  - 如果 46 档的 xpsnr 比 50 档低超过 2 分，或者画面肉眼可见方块，就把 `minLevel` 提高到 48。
  - 如果 74 档和 72 档的分数差小于 0.1 分，`maxLevel` 保持 72；否则提高到 74。

  调整常量后要重跑 Task 6 的测试。

- [ ] **Step 4: 把 Step 2 的结果表写进 `CHANGELOG.md` 的 `[Unreleased]` 段落：中文写一行摘要，再附上数字**

- [ ] **Step 5: Commit**：`Verify constant-quality fast tier against the legacy encoder`
