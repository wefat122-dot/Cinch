# Cinch 设计文档

> **一句话定位**：macOS 上的 4K HDR 视频转码工具。拖入视频 → 滑一下目标体积 → 得到 ≤5GB 的 HDR10 MP4，画质接近原片。

**项目代号**：Cinch · **目标平台**：macOS 15+ (Apple Silicon only) · **文档版本**：v1.0 · **日期**：2026-11-30

---

## 1. 项目目标与核心价值

### 1.1 用户故事

> 我有一堆从流媒体下载的 4K HDR 片源（每部约 15-25GB），想把它们压到 5GB 以内方便存档，同时希望画质几乎不损失、HDR 效果保留、音轨字幕可控。HandBrake 参数太多容易选错，Compressor 不够纯粹。我想要一个**就做这一件事**的工具。

### 1.2 必须做到的事

| # | 需求 | 验收标准 |
|---|---|---|
| 1 | 体积严格 ≤ 5GB | 任何一次转码输出 ≤ 用户设定上限，误差 < 0.5% |
| 2 | 画质接近原片 | 4K HDR 20GB 源 → 5GB 输出，正常观看距离肉眼难区分 |
| 3 | HDR10 保留 | 色彩元数据 + 静态元数据（MaxCLL/MaxFALL/Mastering display）完整透传 |
| 4 | 容器 MP4 | 所有 Apple 设备原生播放 |
| 5 | 速度 | 快速档 4K/2h ≤ 40 分钟；精准档可接受数小时 |
| 6 | 简洁 | 主界面只需一个滑块 + 一个按钮，高级选项折叠 |
| 7 | 批量 | 支持队列，串行处理，失败跳过 |
| 8 | 字幕 | 内嵌字幕全部保留，默认轨自动显示 |
| 9 | 音频智能 | TrueHD/Atmos 默认降混为 Dolby 立体声省空间 |

### 1.3 刻意不做的事（v1 范围外）

- Dolby Vision（Profile 5/7/8 都复杂，v2 再考虑）
- HDR10+ 动态元数据
- AV1 编码（M4 base 无硬件支持；软件档可扩展）
- 视频剪辑 / 裁剪 / 滤镜
- iPhone 联动（架构预留，v2 可加）
- 多机分布式编码

---

## 2. 架构总览

### 2.1 分层架构

```
┌──────────────────────────────────────────────────┐
│  UI Layer (SwiftUI)                              │
│  MainView, FileRow, AdvancedPanel, ProgressView  │
└────────────────┬─────────────────────────────────┘
                 │ ObservableObject / @Observable
┌────────────────▼─────────────────────────────────┐
│  Application Layer                               │
│  TranscodeQueue, Session, Settings, Notifier     │
└────────────────┬─────────────────────────────────┘
                 │
┌────────────────▼─────────────────────────────────┐
│  Core Layer (Domain Logic)                       │
│  ┌──────────────┬──────────────┬──────────────┐  │
│  │ PreAnalyzer  │ BitrateBudget│ TrackSelector│  │
│  │ HDRDetector  │ SubtitleHdlr │ AudioDownmix │  │
│  └──────────────┴──────────────┴──────────────┘  │
└────────────────┬─────────────────────────────────┘
                 │
┌────────────────▼─────────────────────────────────┐
│  Encoder Layer                                   │
│  ┌─────────────────────┬────────────────────┐    │
│  │ HardwareEncoder     │ SoftwareEncoder    │    │
│  │ (VideoToolbox)      │ (x265 via ffmpeg)  │    │
│  └─────────────────────┴────────────────────┘    │
└────────────────┬─────────────────────────────────┘
                 │
┌────────────────▼─────────────────────────────────┐
│  Platform Layer                                  │
│  AVFoundation, VideoToolbox, Embedded ffmpeg     │
└──────────────────────────────────────────────────┘
```

### 2.2 单个转码任务的数据流

```
源文件.mkv
    │
    ├─→ [FFprobe] ─→ MediaMetadata (时长, 分辨率, 色彩空间,
    │                                音频轨道, 字幕轨道, HDR 元数据)
    │
    ├─→ [HDRDetector] ─→ ColorProfile { HDR10 | SDR }
    │
    ├─→ [PreAnalyzer] ─→ ComplexityCurve (每秒复杂度得分)
    │       │
    │       └─→ [BitrateBudget] ─→ BitrateCurve + AudioBudget + SubtitleBudget
    │
    ├─→ [TrackSelector] ─→ User 勾选的轨道
    │       └─→ [AudioDownmix] ─→ 转码/透传每条音轨
    │
    ├─→ [Encoder] (Hardware or Software) 按 BitrateCurve 编码视频
    │       │
    │       ├─ VT Mode: 分段设 AverageBitRate + DataRateLimits
    │       └─ x265 Mode: 2-pass ABR with --hdr10-opt
    │
    └─→ [Muxer (ffmpeg)] 合成最终 MP4
            │
            └─→ 输出: 原名.transcoded.mp4
```

### 2.3 并发模型

- **UI 层**：主线程，`@MainActor`
- **Queue 层**：串行执行（Swift Concurrency `AsyncStream` + `Task`）
- **单个任务内部**：
  - 预分析 / 编码走各自的 `Task`
  - 编码器输出通过 `AsyncStream<EncodeProgress>` 流式上报
  - ffmpeg 子进程通过 `Process` + `Pipe` 读 stderr 解析进度

---

## 3. 技术栈

| 层 | 选型 | 原因 |
|---|---|---|
| 语言 | **Swift 6.0** | 原生 macOS，严格并发，性能顶 |
| UI | **SwiftUI** | 声明式，暗色模式/Dynamic Type/无障碍自动 |
| 视频 API | **AVFoundation + VideoToolbox** | Apple 原生硬件编码 |
| 软件编码 | **x265**（通过内嵌 ffmpeg） | 真 2-pass + HDR10 |
| 探测/分析 | **ffprobe + libavfilter** | 场景复杂度分析 |
| 并发 | **Swift Concurrency** (async/await, actors) | 内建、类型安全 |
| 构建 | **Xcode 16 + xcodegen** | 配置化，git 友好 |
| 依赖管理 | **Swift Package Manager** (核心库) + **二进制内嵌**（ffmpeg） | 简单 |
| 日志 | **os.Logger** | 原生 Console.app 可见 |
| 设置持久化 | **UserDefaults** (轻) / **AppStorage** | SwiftUI 原生 |

**版本要求**：
- macOS 15.0 (Sequoia)
- Xcode 16.0+
- Swift 6.0
- 内嵌 ffmpeg 7.1 + x265 4.0 (arm64)

---

## 4. 项目结构

```
cinch/
├── Cinch.xcodeproj/          # xcodegen 生成，不提交
├── project.yml               # xcodegen 配置源
├── Package.resolved          # SPM 锁
├── .gitignore
├── README.md
├── DESIGN.md                 # 本文档
├── CHANGELOG.md
├── LICENSE
│
├── Cinch/                    # 主 App Target
│   ├── App/
│   │   ├── CinchApp.swift              # @main, Scene
│   │   ├── AppDelegate.swift            # NSApplicationDelegate (Dock 进度)
│   │   └── Info.plist
│   │
│   ├── UI/
│   │   ├── MainView.swift               # 主窗口根视图
│   │   ├── DropZoneView.swift           # 拖放区 / 空态
│   │   ├── FileRowView.swift            # 文件行（文件名 / 元数据 / 进度）
│   │   ├── AdvancedPanel.swift          # 右侧折叠高级选项
│   │   ├── ProgressOverlay.swift        # 转码中覆盖层
│   │   ├── AudioTrackPicker.swift       # 音轨选择 + 降混选项
│   │   ├── SubtitleTrackPicker.swift    # 字幕选择 + 默认轨
│   │   ├── TierSegment.swift            # 快速/精准切换
│   │   └── Settings/
│   │       └── SettingsView.swift        # 偏好设置窗口
│   │
│   ├── Models/
│   │   ├── MediaFile.swift              # 输入文件
│   │   ├── MediaMetadata.swift          # ffprobe 结果
│   │   ├── TranscodeJob.swift           # 一个任务的完整配置
│   │   ├── EncoderTier.swift            # .fast | .precise
│   │   ├── ColorProfile.swift           # HDR10 | SDR
│   │   ├── AudioTrack.swift
│   │   ├── SubtitleTrack.swift
│   │   ├── BitrateCurve.swift
│   │   ├── TranscodeProgress.swift
│   │   └── TranscodeError.swift
│   │
│   ├── Core/
│   │   ├── Analysis/
│   │   │   ├── Probe.swift              # ffprobe 封装
│   │   │   ├── PreAnalyzer.swift        # 场景复杂度扫描
│   │   │   ├── HDRDetector.swift
│   │   │   └── BitrateBudget.swift      # 码率分配算法
│   │   │
│   │   ├── Encoder/
│   │   │   ├── EncoderProtocol.swift    # 统一接口
│   │   │   ├── HardwareEncoder.swift    # VideoToolbox 实现
│   │   │   ├── SoftwareEncoder.swift    # ffmpeg+x265 实现
│   │   │   ├── VTSession.swift          # VT 会话包装
│   │   │   └── X265Options.swift        # x265 参数构造
│   │   │
│   │   ├── Audio/
│   │   │   ├── AudioTrackPlanner.swift  # 决定每轨保留/降混
│   │   │   └── DownmixMatrix.swift      # Dolby PLII 系数
│   │   │
│   │   ├── Subtitle/
│   │   │   └── SubtitlePlanner.swift
│   │   │
│   │   ├── HDR/
│   │   │   ├── HDR10Metadata.swift
│   │   │   └── ColorMetadata.swift
│   │   │
│   │   ├── Mux/
│   │   │   └── MP4Muxer.swift           # 调 ffmpeg 封装
│   │   │
│   │   └── FFmpeg/
│   │       ├── FFmpegBinary.swift        # 定位内嵌二进制
│   │       ├── FFmpegProcess.swift       # 子进程 + 进度解析
│   │       └── FFprobeProcess.swift
│   │
│   ├── Application/
│   │   ├── TranscodeQueue.swift          # 串行队列
│   │   ├── TranscodeSession.swift        # 一个任务从头到尾的 orchestrator
│   │   ├── AppSettings.swift             # @AppStorage 封装
│   │   ├── NotificationCenter.swift      # macOS 系统通知
│   │   └── DockProgress.swift            # Dock 图标进度
│   │
│   └── Resources/
│       ├── Assets.xcassets               # App icon, 色板
│       ├── ffmpeg                        # 内嵌二进制 (构建时放进来)
│       └── Localizable.xcstrings
│
├── CinchTests/                           # 单元测试
│   ├── BitrateBudgetTests.swift
│   ├── HDRDetectorTests.swift
│   ├── DownmixMatrixTests.swift
│   └── Fixtures/                         # 小的测试视频
│
├── CinchUITests/                         # UI 测试（可选）
│
└── Scripts/
    ├── build-ffmpeg.sh                   # 静态编译 ffmpeg + x265 for arm64
    ├── codesign.sh                       # 签名
    ├── notarize.sh                       # 公证
    └── xcodegen.sh                       # 封装 xcodegen 命令
```

---

## 5. 核心模块详细设计

### 5.1 数据模型

#### `MediaFile`（输入文件）

```swift
struct MediaFile: Identifiable, Hashable {
    let id: UUID
    let url: URL
    let displayName: String       // 文件名去扩展名
    var metadata: MediaMetadata?  // 探测后填入
    var state: State = .pending
    
    enum State {
        case pending
        case analyzing
        case ready
        case queued
        case encoding(progress: Double)
        case completed(output: URL)
        case failed(TranscodeError)
        case skipped
    }
}
```

#### `MediaMetadata`（ffprobe 的结构化结果）

```swift
struct MediaMetadata {
    let duration: TimeInterval
    let fileSize: Int64
    let container: String            // "matroska", "mp4"
    let video: VideoStream
    let audioTracks: [AudioTrack]
    let subtitleTracks: [SubtitleTrack]
    let chapters: [Chapter]
}

struct VideoStream {
    let codec: String                // "hevc", "h264", "av1"
    let width: Int
    let height: Int
    let frameRate: Double
    let bitDepth: Int                // 8 | 10 | 12
    let pixelFormat: String          // "yuv420p10le"
    let colorPrimaries: String?      // "bt2020"
    let colorTransfer: String?       // "smpte2084" (PQ) | "arib-std-b67" (HLG)
    let colorSpace: String?          // "bt2020nc"
    let hdr10Metadata: HDR10Metadata?
}

struct AudioTrack {
    let index: Int                   // ffprobe stream index
    let codec: String                // "truehd", "eac3", "ac3", "dts", "aac"
    let channels: Int
    let channelLayout: String        // "7.1", "5.1", "stereo"
    let sampleRate: Int
    let bitrate: Int?                // kbps
    let language: String?            // ISO 639-2 "eng", "chi"
    let title: String?
    let isDefault: Bool
    let isCommentary: Bool           // 通过 title 启发式判断
    let isAtmos: Bool                // TrueHD + Atmos 元数据
}

struct SubtitleTrack {
    let index: Int
    let codec: String                // "subrip", "ass", "hdmv_pgs_subtitle"
    let language: String?
    let title: String?
    let isDefault: Bool
    let isForced: Bool
    let isGraphical: Bool            // PGS/SUP/VobSub 是图形字幕
}
```

#### `TranscodeJob`（一个完整任务的配置）

```swift
struct TranscodeJob: Identifiable {
    let id: UUID
    let input: MediaFile
    var outputURL: URL
    
    // 编码选择
    var tier: EncoderTier            // .fast | .precise
    var targetSizeMB: Int            // 1000 - 5000
    var allowSoftwareFallback: Bool
    
    // 音频计划
    var audioPlan: [AudioTrackPlan]
    
    // 字幕计划
    var subtitlePlan: SubtitlePlan
    
    // 分析结果
    var analysis: AnalysisResult?
    
    // 运行时
    var state: RunState = .pending
}

struct AudioTrackPlan {
    let source: AudioTrack
    var include: Bool
    var action: Action
    
    enum Action {
        case passthrough                 // 原样复制
        case downmixDolbyStereo          // AC-3 192k + PLII
        case downmixDolby51              // AC-3 640k 5.1
        case transcodeAAC(bitrate: Int)
    }
}

struct SubtitlePlan {
    var includeEmbedded: Bool            // 默认 true, 全部保留
    var defaultLanguage: String?         // 默认显示哪条
    var externalSubtitle: ExternalSubtitle?
    
    enum ExternalSubtitle {
        case none
        case embedSoft(url: URL)
        case burnIn(url: URL)
    }
}
```

---

### 5.2 预分析器（`PreAnalyzer`）

**目标**：扫一遍源文件，为每秒生成一个"复杂度分数"，供 `BitrateBudget` 按场景分配码率。

**实现**：调用 ffmpeg 的 `select` 和 `scenedetect` 滤镜 + `signalstats` 收集统计：

```bash
ffmpeg -i input.mkv \
  -vf "select='gt(scene,0.2)',signalstats,metadata=mode=print:file=-" \
  -an -sn -f null -
```

**解析**：从 stderr 流式解析每秒的 YAVG（亮度均值）和场景切换点。

**输出**：

```swift
struct ComplexityCurve {
    let samples: [ComplexitySample]      // 每秒一个
    let sceneChanges: [TimeInterval]     // 场景切换时间点
    let avgComplexity: Double            // 全片均值
    let peakComplexity: Double
}

struct ComplexitySample {
    let timestamp: TimeInterval
    let complexity: Double               // 0.0 - 1.0
}
```

**性能**：4K 2 小时 ≈ 90-180 秒（主要瓶颈是磁盘 IO）。

---

### 5.3 码率预算算法（`BitrateBudget`）

**目标**：给定目标总体积 + 复杂度曲线，输出一条按场景分配的码率曲线 + 音频/字幕/容器预算。

```swift
struct BitrateBudget {
    static func compute(
        duration: TimeInterval,
        targetSizeMB: Int,
        complexityCurve: ComplexityCurve,
        audioPlan: [AudioTrackPlan],
        subtitlePlan: SubtitlePlan
    ) -> BitrateCurve {
        // 1. 总预算
        let totalBytes = Int64(targetSizeMB) * 1024 * 1024
        
        // 2. 预留容器 overhead（MP4 约 1% + 100 KB 每分钟）
        let containerOverhead = totalBytes / 100 + Int64(duration / 60) * 100_000
        
        // 3. 音频预算
        let audioBytes = audioPlan.reduce(0) { sum, plan in
            guard plan.include else { return sum }
            return sum + plan.estimatedBytes(duration: duration)
        }
        
        // 4. 字幕预算（mov_text 很小，忽略不计可以，但图形字幕要留）
        let subtitleBytes: Int64 = subtitlePlan.estimatedBytes
        
        // 5. 视频总预算
        let videoBytes = totalBytes - containerOverhead - audioBytes - subtitleBytes
        let avgVideoBitrate = Int(Double(videoBytes) * 8 / duration)  // bps
        
        // 6. 按复杂度曲线分配到每段
        let segments = allocateByComplexity(
            curve: complexityCurve,
            avgBitrate: avgVideoBitrate,
            minBitrate: Int(Double(avgVideoBitrate) * 0.5),
            maxBitrate: Int(Double(avgVideoBitrate) * 1.8)
        )
        
        return BitrateCurve(
            avgBitrate: avgVideoBitrate,
            segments: segments,
            vbvMaxrate: Int(Double(avgVideoBitrate) * 1.8),
            vbvBufsize: Int(Double(avgVideoBitrate) * 3.6)  // 2 秒缓冲
        )
    }
    
    /// 复杂场景得分 × 该段时长 ÷ 总加权时长 × 总视频预算
    private static func allocateByComplexity(...) -> [BitrateSegment] { ... }
}

struct BitrateCurve {
    let avgBitrate: Int                  // bps, 均值
    let segments: [BitrateSegment]       // 分段
    let vbvMaxrate: Int                  // 峰值码率上限
    let vbvBufsize: Int                  // VBV buffer
}

struct BitrateSegment {
    let start: TimeInterval
    let end: TimeInterval
    let bitrate: Int                     // bps
}
```

**算法要点**：
- 用加权平均：`segment_bitrate = avg_bitrate × (complexity[i] / mean_complexity)`
- Clamp 到 `[min, max]` 防止极端值
- 保证 `Σ (segment_bitrate × duration) == total_video_bits`（用最后一段兜底调平）

---

### 5.4 硬件编码器（VideoToolbox）

**接口统一**：

```swift
protocol Encoder {
    func encode(
        job: TranscodeJob,
        curve: BitrateCurve,
        progress: @escaping (EncodeProgress) -> Void
    ) async throws -> URL  // 输出临时文件
}
```

#### `HardwareEncoder` 核心逻辑

```swift
final class HardwareEncoder: Encoder {
    func encode(...) async throws -> URL {
        // 1. 创建 AVAssetReader 读源
        let reader = try AVAssetReader(asset: AVURLAsset(url: job.input.url))
        let videoOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String:
                    kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                // 让 reader 输出 10-bit YUV
            ]
        )
        reader.add(videoOutput)
        
        // 2. 创建 VTCompressionSession
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: [
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
            ] as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard status == noErr, let session else { throw TranscodeError.vtInitFailed }
        
        // 3. 配置 HEVC 10-bit + HDR10
        try configure(session: session, job: job, curve: curve)
        
        // 4. 流式编码：按时间戳查 curve 找到当前段的目标码率，动态更新
        var currentSegmentIndex = 0
        var outputBytes: Int64 = 0
        let outputURL = TempFileManager.makeTempFile(extension: "hevc")
        let outputWriter = FileHandle(forWritingTo: outputURL)
        
        while reader.status == .reading {
            guard let sampleBuffer = videoOutput.copyNextSampleBuffer() else { break }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            
            // 到下一段了？更新码率
            let segment = curve.segments[currentSegmentIndex]
            if pts >= segment.end, currentSegmentIndex + 1 < curve.segments.count {
                currentSegmentIndex += 1
                let next = curve.segments[currentSegmentIndex]
                VTSessionSetProperty(session, 
                    key: kVTCompressionPropertyKey_AverageBitRate, 
                    value: next.bitrate as CFNumber)
            }
            
            // 硬上限反馈：如果已输出字节超过了按进度应有的量，临时调低
            let expectedBytes = Int64(Double(job.targetSizeMB) * 1024 * 1024 * (pts / duration))
            if outputBytes > expectedBytes * 11 / 10 {   // 超支 10%
                let throttled = Int(Double(segment.bitrate) * 0.8)
                VTSessionSetProperty(session, 
                    key: kVTCompressionPropertyKey_AverageBitRate, 
                    value: throttled as CFNumber)
            }
            
            // 编码
            VTCompressionSessionEncodeFrame(
                session: session,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: pts,
                duration: .invalid,
                frameProperties: nil,
                sourceFrameRefcon: nil,
                infoFlagsOut: nil
            )
            // 在回调中把编码后的 NAL 单元写入 outputWriter，累计 outputBytes
            // 通过 AsyncStream 上报 progress
        }
        
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)
        
        return outputURL
    }
    
    private func configure(session: VTCompressionSession, job: TranscodeJob, curve: BitrateCurve) throws {
        // Profile Main 10
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel,
                             value: kVTProfileLevel_HEVC_Main10_AutoLevel)
        
        // 10-bit output
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_PixelTransferProperties,
                             value: [kVTPixelTransferPropertyKey_RealTime: false] as CFDictionary)
        
        // Color
        if let profile = job.input.metadata?.video.hdr10Metadata {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries,
                                 value: kCMFormatDescriptionColorPrimaries_ITU_R_2020)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction,
                                 value: kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix,
                                 value: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020)
            
            // HDR10 metadata
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MasteringDisplayColorVolume,
                                 value: profile.masteringDisplaySEI as CFData)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ContentLightLevelInfo,
                                 value: profile.cllSEI as CFData)
        }
        
        // Bitrate control
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate,
                             value: curve.avgBitrate as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits,
                             value: [curve.vbvMaxrate / 8, 1] as CFArray)  // bytes per second
        
        // Keyframe interval = 2s
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval,
                             value: Int(job.input.metadata?.video.frameRate ?? 24) * 2 as CFNumber)
        
        // Preserve HDR SEI
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_HDRMetadataInsertionMode,
                             value: kVTHDRMetadataInsertionMode_Auto)
    }
}
```

**关键 API**：
- `VTCompressionSessionCreate` + `kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder`
- `kVTCompressionPropertyKey_AverageBitRate`（运行时可改）
- `kVTCompressionPropertyKey_DataRateLimits`（滑动窗口上限）
- `kVTCompressionPropertyKey_MasteringDisplayColorVolume` + `ContentLightLevelInfo`（HDR10）
- `kVTCompressionPropertyKey_HDRMetadataInsertionMode`（自动透传）

---

### 5.5 软件编码器（x265 via ffmpeg）

**使用内嵌的 ffmpeg 二进制，通过 Process 调用**。

#### 两趟编码流程

**第 1 遍（统计）**：

```bash
ffmpeg -y -hwaccel videotoolbox -i input.mkv \
  -map 0:v:0 \
  -c:v libx265 -preset slow -pix_fmt yuv420p10le \
  -x265-params "pass=1:stats=/tmp/cinch.stats:bitrate=5000:vbv-maxrate=9000:vbv-bufsize=18000:hdr10=1:hdr10-opt=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,50):max-cll=1000,400:repeat-headers=1" \
  -an -sn -f null /dev/null
```

**第 2 遍（实际编码）**：

```bash
ffmpeg -y -hwaccel videotoolbox -i input.mkv \
  -map 0:v:0 \
  -c:v libx265 -preset slow -pix_fmt yuv420p10le \
  -x265-params "pass=2:stats=/tmp/cinch.stats:bitrate=5000:vbv-maxrate=9000:vbv-bufsize=18000:hdr10=1:hdr10-opt=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:master-display=...:max-cll=...:repeat-headers=1" \
  -f hevc /tmp/cinch-video.hevc
```

#### Swift 封装

```swift
final class SoftwareEncoder: Encoder {
    private let ffmpeg: URL                      // 内嵌二进制路径
    
    func encode(...) async throws -> URL {
        let statsFile = TempFileManager.makeTempFile(extension: "stats")
        
        // Pass 1
        try await runPass(pass: 1, statsFile: statsFile, 
                          job: job, curve: curve, output: nil, 
                          progress: { p in progress(.init(pass: 1, fraction: p)) })
        
        // Pass 2
        let outputURL = TempFileManager.makeTempFile(extension: "hevc")
        try await runPass(pass: 2, statsFile: statsFile,
                          job: job, curve: curve, output: outputURL,
                          progress: { p in progress(.init(pass: 2, fraction: p)) })
        
        return outputURL
    }
    
    private func runPass(pass: Int, ...) async throws {
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = buildArguments(pass: pass, ...)
        
        let errPipe = Pipe()
        process.standardError = errPipe
        
        // 流式读 stderr 解析 "frame= xxx time= hh:mm:ss ..."
        let stream = AsyncStream<Data> { continuation in
            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { continuation.finish() } 
                else { continuation.yield(data) }
            }
        }
        
        try process.run()
        
        for await chunk in stream {
            if let progressValue = FFmpegProgressParser.parse(chunk) {
                progress(progressValue)
            }
        }
        
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw TranscodeError.ffmpegFailed(code: process.terminationStatus)
        }
    }
}
```

---

### 5.6 音频处理

#### 自动决策

```swift
struct AudioTrackPlanner {
    static func plan(_ track: AudioTrack) -> AudioTrackPlan.Action {
        // 评论音轨默认不保留
        if track.isCommentary { return .passthrough }  // UI 默认不勾选
        
        switch track.codec {
        case "truehd", "mlp":
            return .downmixDolbyStereo
        case "eac3":
            // 普通 EAC3 透传
            if track.isAtmos {
                return .downmixDolbyStereo
            }
            return .passthrough
        case "dts":
            // DTS-HD MA / DTS:X 降混
            if track.bitrate ?? 0 > 1_000_000 {
                return .downmixDolbyStereo
            }
            return .passthrough
        case "ac3", "aac", "opus", "flac":
            return .passthrough
        default:
            return .transcodeAAC(bitrate: 256)
        }
    }
    
    static func detectCommentary(title: String?) -> Bool {
        guard let t = title?.lowercased() else { return false }
        return t.contains("commentary") || t.contains("director") 
            || t.contains("评论") || t.contains("commentar")
    }
}
```

#### Dolby Pro Logic II 下混（ffmpeg 滤镜）

```
-af "pan=stereo|c0=0.707*FC+1.0*FL+0.707*BL-0.707*BR-0.707*SL+0.707*SR|c1=0.707*FC+1.0*FR+0.707*BR-0.707*BL-0.707*SR+0.707*SL"
-c:a ac3 -b:a 192k -ac 2
```

打包成统一的音频转码命令段，给 muxer 用。

---

### 5.7 字幕处理

**内嵌字幕**：
- SRT / ASS → 转 mov_text（丢失样式但保留文本）：`-c:s mov_text`
- PGS/SUP 图形字幕：MP4 容器不支持，**自动跳过并在日志里提示**（v1 不做 OCR）

**默认显示**：第一条字幕设 `default + forced` flag：
```
-disposition:s:0 default+forced
```

**外挂字幕**：

```swift
switch plan.externalSubtitle {
case .none: break
case .embedSoft(let url):
    // 加 -i url，-map 到输出
case .burnIn(let url):
    // 用 ffmpeg -vf "subtitles=url:force_style='FontName=PingFang SC,FontSize=24'"
    // 注意：烧录字幕需要在编码前应用，软件档可以直接接 x265 pipeline
    // 硬件档需要 CoreImage filter 或 MetalPetal
}
```

---

### 5.8 Mux (最终合成)

视频 (.hevc raw) + 音频 (多条) + 字幕 → MP4：

```bash
ffmpeg -y \
  -r 23.976 -i /tmp/cinch-video.hevc \
  -i input.mkv \
  -map 0:v:0 \
  -map 1:a:0 -c:a:0 copy \
  -map 1:a:1 -c:a:1 ac3 -b:a:1 192k -ac:a:1 2 -af:a:1 "pan=stereo|c0=...|c1=..." \
  -map 1:s:0 -c:s:0 mov_text \
  -disposition:s:0 default+forced \
  -movflags +faststart \
  -metadata:s:v:0 language=eng \
  output.transcoded.mp4
```

**`faststart`** 很重要 —— 让元数据放在文件开头，网络/预览时不用读整个文件。

---

### 5.9 队列管理

```swift
@MainActor
@Observable
final class TranscodeQueue {
    var jobs: [TranscodeJob] = []
    var currentJob: TranscodeJob.ID?
    private var task: Task<Void, Never>?
    
    func add(_ file: MediaFile) { ... }
    func remove(_ id: TranscodeJob.ID) { ... }
    func start() {
        guard task == nil else { return }
        task = Task { await runLoop() }
    }
    func cancel() { task?.cancel(); task = nil }
    
    private func runLoop() async {
        for index in jobs.indices where !Task.isCancelled {
            guard jobs[index].state == .pending else { continue }
            currentJob = jobs[index].id
            
            do {
                let session = TranscodeSession(job: jobs[index])
                try await session.run { progress in
                    self.jobs[index].state = .encoding(progress: progress.fraction)
                }
                jobs[index].state = .completed(output: session.outputURL)
                await Notifier.send(.success(file: jobs[index]))
            } catch {
                jobs[index].state = .failed(error as? TranscodeError ?? .unknown)
                await Notifier.send(.failure(file: jobs[index], error: error))
                // 自动跳过，继续下一个
            }
        }
        currentJob = nil
        task = nil
    }
}
```

---

## 6. UI 设计

### 6.1 主窗口

**默认状态**（无文件）：

```
┌─────────────────────────────────────────┐
│  Cinch                           ⚙️  —  □ │
├─────────────────────────────────────────┤
│                                          │
│          ⬇️                              │
│    拖入 4K 视频或点击选择                 │
│    支持 .mkv .mp4 .mov .ts ...           │
│                                          │
└─────────────────────────────────────────┘
```

**加入文件后**：

```
┌──────────────────────────────────────────┐
│  Cinch                            ⚙️  —  □ │
├──────────────────────────────────────────┤
│ 📼 Movie.2024.2160p.WEBDL.mkv            │
│    3840×2160 HDR10 · 2h 14m · 18.2 GB    │
│    ████████████░░░░ 分析中...            │
├──────────────────────────────────────────┤
│  📼 + 添加文件                            │
├──────────────────────────────────────────┤
│  编码:  [⚡ 快速]  [💎 精准]              │
│  体积:  ━━━━━━━━━●━━━  5.0 GB            │
│                                           │
│  [ 开始转码（2 个文件 · 预计 1h 15m）]    │
└──────────────────────────────────────────┘
```

### 6.2 文件行

每个文件行可展开查看/编辑：
- 音轨列表（默认根据 `AudioTrackPlanner` 预填）
- 字幕列表（默认全选）
- 添加外挂字幕按钮

### 6.3 右侧高级面板（⚙️ 展开）

- 输出目录（默认记住的路径）
- 输出命名模板
- 快速档高级：峰值码率上限（Mbps）、关键帧间隔（秒）
- 精准档高级：x265 preset (medium/slow/slower)、tune (none/grain)
- 预分析强度（快/中/深）
- 结果通知方式

### 6.4 转码进度视图

转码开始后主视图切换：

```
┌──────────────────────────────────────────┐
│  Movie.2024.2160p.WEBDL.mkv              │
│  💎 精准档 · x265 slow · Pass 2/2         │
├──────────────────────────────────────────┤
│  ████████████████░░░░░░░░ 62%            │
│                                           │
│  当前 fps:  4.2                           │
│  已编码:    1h 23m / 2h 14m              │
│  当前体积:  2.8 GB / 5.0 GB              │
│  剩余时间:  约 2h 05m                     │
│                                           │
│  [暂停]  [取消]                           │
└──────────────────────────────────────────┘
```

---

## 7. ffmpeg 内嵌方案

### 7.1 为什么内嵌

- 用户不需要 `brew install ffmpeg`
- 版本可控（避免系统 ffmpeg 不带 libx265 10-bit）
- 单 `.app` 分发

### 7.2 构建脚本（`Scripts/build-ffmpeg.sh`）

**在 macOS 上手动跑一次**，产物放到 `Cinch/Resources/ffmpeg`，提交进仓库（Git LFS 可选）。

```bash
#!/bin/bash
set -e
WORKDIR="$HOME/cinch-build"
PREFIX="$WORKDIR/install"
mkdir -p "$WORKDIR" && cd "$WORKDIR"

# 1. x265
if [ ! -d x265 ]; then
    git clone --depth 1 https://bitbucket.org/multicoreware/x265_git.git x265
fi
cd x265/build/linux && cmake -G "Unix Makefiles" \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DENABLE_SHARED=OFF \
    -DENABLE_HDR10_PLUS=OFF \
    -DENABLE_CLI=OFF \
    ../../source
make -j$(sysctl -n hw.ncpu) && make install
cd "$WORKDIR"

# 2. ffmpeg
if [ ! -d ffmpeg ]; then
    git clone --depth 1 -b release/7.1 https://git.ffmpeg.org/ffmpeg.git
fi
cd ffmpeg
./configure \
    --prefix="$PREFIX" \
    --arch=arm64 \
    --cc="clang -arch arm64" \
    --enable-static --disable-shared \
    --disable-debug --enable-stripping \
    --enable-videotoolbox \
    --enable-gpl --enable-libx265 \
    --extra-cflags="-I$PREFIX/include" \
    --extra-ldflags="-L$PREFIX/lib" \
    --disable-ffplay --disable-doc \
    --disable-network --disable-protocols \
    --enable-protocol=file,pipe
make -j$(sysctl -n hw.ncpu)

# 3. 拷贝到 App Resources
cp ffmpeg "$CINCH_REPO/Cinch/Resources/ffmpeg"
cp ffprobe "$CINCH_REPO/Cinch/Resources/ffprobe"
echo "ffmpeg binary: $(du -h "$CINCH_REPO/Cinch/Resources/ffmpeg")"
```

**体积预估**：ffmpeg + libx265 静态编译后约 12-15 MB，arm64 only，Release 构建 strip 后更小。

### 7.3 运行时调用

```swift
enum FFmpegBinary {
    static var url: URL {
        Bundle.main.url(forResource: "ffmpeg", withExtension: nil)!
    }
    static var probeURL: URL {
        Bundle.main.url(forResource: "ffprobe", withExtension: nil)!
    }
}
```

**权限**：`Info.plist` 加 `com.apple.security.app-sandbox = NO`（因为要跑子进程且访问用户选择的任意文件）。签名时用 Developer ID + Hardened Runtime + `allow-unsigned-executable-memory` entitlement。

---

## 8. 构建与分发

### 8.1 xcodegen 配置（`project.yml`）

```yaml
name: Cinch
options:
  bundleIdPrefix: com.wefat122
  deploymentTarget:
    macOS: "15.0"
  developmentLanguage: en

settings:
  base:
    SWIFT_VERSION: "6.0"
    MACOSX_DEPLOYMENT_TARGET: "15.0"
    ARCHS: arm64
    ENABLE_HARDENED_RUNTIME: YES
    CODE_SIGN_STYLE: Automatic

targets:
  Cinch:
    type: application
    platform: macOS
    sources:
      - path: Cinch
    resources:
      - path: Cinch/Resources/ffmpeg
      - path: Cinch/Resources/ffprobe
      - path: Cinch/Resources/Assets.xcassets
    info:
      path: Cinch/App/Info.plist
      properties:
        LSMinimumSystemVersion: "15.0"
        NSHighResolutionCapable: true
        CFBundleDocumentTypes:
          - CFBundleTypeName: Video
            LSItemContentTypes:
              - public.movie
              - public.video
            LSHandlerRank: Alternate
    entitlements:
      path: Cinch/App/Cinch.entitlements
      properties:
        com.apple.security.app-sandbox: false
        com.apple.security.cs.allow-unsigned-executable-memory: true

  CinchTests:
    type: bundle.unit-test
    platform: macOS
    sources:
      - path: CinchTests
    dependencies:
      - target: Cinch
```

### 8.2 首次构建步骤（在 Mac 上）

```bash
cd ~/cinch
brew install xcodegen
bash Scripts/build-ffmpeg.sh    # 只需要跑一次，产物提交进仓库
xcodegen generate
open Cinch.xcodeproj
# Xcode 里 ⌘R 运行
```

### 8.3 Release 构建

```bash
xcodebuild -scheme Cinch -configuration Release -derivedDataPath build
# .app 在 build/Build/Products/Release/Cinch.app
# 签名 + 公证脚本：Scripts/codesign.sh + Scripts/notarize.sh
```

---

## 9. 测试策略

### 9.1 单元测试（CinchTests）

| 测试文件 | 覆盖 |
|---|---|
| `BitrateBudgetTests.swift` | 预算分配算法边界：极短/极长视频、全 I 帧、全黑屏 |
| `HDRDetectorTests.swift` | HDR10 / HLG / SDR 片源元数据解析 |
| `DownmixMatrixTests.swift` | PLII 系数矩阵正确性（对比 Dolby 官方） |
| `AudioTrackPlannerTests.swift` | 智能音轨决策各种 codec/title |
| `FFmpegProgressParserTests.swift` | stderr 进度解析各种格式 |

### 9.2 集成测试

- **固定短片测试**：10 秒 HDR10 片段 + 5 秒 Atmos 音轨 → 走完整流程 → 验证输出 元数据 + 体积 + 画质（SSIM/VMAF）
- **性能测试**：1 分钟 4K HDR → 测编码速度 fps

### 9.3 手工测试清单

- [ ] 4K HDR10 20GB 流媒体片源 → 快速档 → 输出 ≤5GB + HDR 保留
- [ ] 同上 → 精准档 → 验证画质更高（VMAF 对比）
- [ ] TrueHD Atmos → Dolby PLII AC-3 → iPhone 原生播放正常
- [ ] 多字幕片源 → 第一条字幕打开视频就显示
- [ ] 加外挂 SRT → 封装 → Apple TV 播放可切换
- [ ] 加外挂 SRT → 烧录 → 视频上永久可见
- [ ] 批量拖入 5 个片源 → 串行完成
- [ ] 中途失败 → 自动跳过并提示
- [ ] SDR 1080p 片源 → 自动降级到 8-bit 模式

---

## 10. 开发路线图

### Milestone 0：脚手架（第 1 天）
- [x] GitHub 仓库 + 分支 + 本设计文档
- [ ] `.gitignore`、`README.md`、`LICENSE`、`project.yml`
- [ ] 空的 `CinchApp.swift` + 占位 `MainView`
- [ ] Xcode 项目能跑起空窗口

### Milestone 1：探测 + 预分析（第 2-3 天）
- [ ] `Scripts/build-ffmpeg.sh` 跑通，产物提交
- [ ] `FFprobeProcess` + `MediaMetadata` 解析
- [ ] `HDRDetector`
- [ ] `PreAnalyzer`（复杂度扫描）
- [ ] 单元测试

### Milestone 2：码率预算 + UI 骨架（第 4-5 天）
- [ ] `BitrateBudget` 算法 + 测试
- [ ] 主窗口 + 拖放 + 文件行
- [ ] 高级面板
- [ ] 目标体积滑块

### Milestone 3：硬件编码器（第 6-8 天）
- [ ] `VTSession` 包装
- [ ] `HardwareEncoder` HEVC 10-bit 基础编码
- [ ] HDR10 元数据注入
- [ ] 分段动态码率调整
- [ ] 硬上限反馈

### Milestone 4：软件编码器（第 9-10 天）
- [ ] `FFmpegProcess` + 进度解析
- [ ] `SoftwareEncoder` 2-pass
- [ ] x265 HDR10 参数构造

### Milestone 5：音频 + 字幕 + Mux（第 11-12 天）
- [ ] `AudioTrackPlanner` + `DownmixMatrix`
- [ ] `SubtitlePlanner`
- [ ] `MP4Muxer`

### Milestone 6：队列 + 通知 + 收尾（第 13-14 天）
- [ ] `TranscodeQueue` 串行
- [ ] 失败重试/跳过
- [ ] 系统通知
- [ ] Dock 进度

### Milestone 7：集成测试 + 画质验证（第 15-16 天）
- [ ] 真实片源端到端测试
- [ ] VMAF 对比
- [ ] 调参优化

### Milestone 8：签名 + 分发（第 17 天）
- [ ] Developer ID 签名
- [ ] 公证
- [ ] Release 构建
- [ ] 第一个 v0.1.0 tag

---

## 11. 风险与应对

| 风险 | 概率 | 影响 | 应对 |
|---|---|---|---|
| VT HEVC 10-bit HDR10 在 M4 base 上有某些特性不支持 | 中 | 高 | Milestone 3 早做验证片段，不行就提前切软件档 |
| VT 的 `AverageBitRate` 运行时修改延迟高 | 中 | 中 | 退到静态 ABR + 更大的 VBV 缓冲 |
| x265 2-pass 太慢，用户不接受 | 低 | 中 | 默认快速档，精准档只在用户主动点才启用 |
| PGS 字幕处理（图形字幕）用户期望 | 中 | 低 | v1 跳过并提示，v2 做 OCR |
| ffmpeg 内嵌二进制被 Gatekeeper 拦 | 中 | 中 | 签名内嵌二进制 + Hardened Runtime + entitlement |
| 10-bit pixel buffer 格式在某些源上不兼容 | 低 | 高 | fallback 到 ffmpeg 转码 pipeline |

---

## 附录 A：参考 FFmpeg 命令

### 探测 HDR10 元数据

```bash
ffprobe -v quiet -print_format json -show_streams -show_format \
  -read_intervals "%+10" input.mkv
```

查 `side_data_list` 字段：
- `type=Mastering display metadata` → MDCV
- `type=Content light level metadata` → CLL

### x265 HDR10 完整参数

```
-c:v libx265 -preset slow -pix_fmt yuv420p10le \
-x265-params "profile=main10:
  hdr10=1:hdr10-opt=1:repeat-headers=1:
  colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:
  master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,50):
  max-cll=1000,400:
  range=limited:
  chromaloc=2:
  bitrate=5000:vbv-maxrate=9000:vbv-bufsize=18000:
  aq-mode=3:aq-strength=1.0:
  psy-rd=2.0:psy-rdoq=1.0"
```

### Dolby PLII 下混矩阵

```
pan=stereo|
c0=0.707*FC + 1.0*FL + 0.707*BL - 0.707*BR - 0.707*SL + 0.707*SR|
c1=0.707*FC + 1.0*FR + 0.707*BR - 0.707*BL - 0.707*SR + 0.707*SL
```

---

## 附录 B：VideoToolbox 关键属性速查

| 属性 | 用途 |
|---|---|
| `kVTCompressionPropertyKey_ProfileLevel` | `kVTProfileLevel_HEVC_Main10_AutoLevel` |
| `kVTCompressionPropertyKey_AverageBitRate` | ABR 目标（可运行时改） |
| `kVTCompressionPropertyKey_DataRateLimits` | `[bytes, seconds]` 滑动窗口上限 |
| `kVTCompressionPropertyKey_MaxKeyFrameInterval` | GOP 长度（帧数） |
| `kVTCompressionPropertyKey_ColorPrimaries` | `kCMFormatDescriptionColorPrimaries_ITU_R_2020` |
| `kVTCompressionPropertyKey_TransferFunction` | `kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ` |
| `kVTCompressionPropertyKey_YCbCrMatrix` | `kCMFormatDescriptionYCbCrMatrix_ITU_R_2020` |
| `kVTCompressionPropertyKey_MasteringDisplayColorVolume` | HDR10 MDCV SEI (CFData) |
| `kVTCompressionPropertyKey_ContentLightLevelInfo` | HDR10 CLL SEI (CFData) |
| `kVTCompressionPropertyKey_HDRMetadataInsertionMode` | `kVTHDRMetadataInsertionMode_Auto` |
| `kVTCompressionPropertyKey_RealTime` | `false`（off-line 编码画质更好） |
| `kVTCompressionPropertyKey_Quality` | 0.0-1.0（CRF 式，不要和 ABR 同时用） |

---

## 附录 C：HDR10 元数据格式

**MasteringDisplayColorVolume SEI**（24 字节 big-endian）：

```
display_primaries_x[3]  (2 bytes each, scaled by 50000)
display_primaries_y[3]  (2 bytes each, scaled by 50000)
white_point_x           (2 bytes, scaled by 50000)
white_point_y           (2 bytes, scaled by 50000)
max_display_mastering_luminance  (4 bytes, scaled by 10000)
min_display_mastering_luminance  (4 bytes, scaled by 10000)
```

**ContentLightLevelInfo SEI**（4 字节）：

```
max_content_light_level     (2 bytes, cd/m²)
max_pic_average_light_level (2 bytes, cd/m²)
```

ffprobe 输出中的 `R(34000,16000)` 意思是 R primary 的 x=0.680, y=0.320（除以 50000）。

---

## 附录 D：术语表

- **HDR10**：静态元数据 HDR 标准，10-bit，BT.2020 色域，PQ 曲线
- **HDR10+**：动态元数据扩展（v1 不做）
- **Dolby Vision**：动态元数据 + 12-bit，多种 Profile（v1 不做）
- **PQ**：Perceptual Quantizer，EOTF 曲线，SMPTE ST 2084
- **HLG**：Hybrid Log-Gamma，HDR 的另一种 EOTF
- **MDCV**：Mastering Display Color Volume
- **CLL**：Content Light Level
- **MaxCLL**：全片最亮像素
- **MaxFALL**：全片画面平均亮度最大值
- **PLII**：Dolby Pro Logic II，矩阵式环绕声下混
- **ABR**：Average Bit Rate
- **VBV**：Video Buffering Verifier
- **VT**：VideoToolbox
- **SEI**：Supplemental Enhancement Information（HEVC 的元数据载体）
- **SSIM / VMAF**：画质客观指标

---

**文档结束。有任何不清楚的地方请在 issue 里记录，实现过程中发现的约束会回写到这里。**
