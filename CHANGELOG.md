# Changelog

所有值得记录的变更。

## [0.0.1] – 2026-11-30 — Scaffolding + core logic

**状态**：代码骨架完成，端到端未验证。

### Added
- M0 项目脚手架：xcodegen + App 入口 + 空窗口 + 冒烟测试
- M1 探测/预分析：ffprobe JSON → `MediaMetadata`，HDR10 元数据提取，
  signalstats metadata log 解析为 `ComplexityCurve`
- M2 码率预算 + UI 骨架：`BitrateBudget`（按复杂度分配，clamp 到 [0.5×, 1.8×]），
  主窗口 / 拖放 / 文件行 / 档位切换 / 体积滑块 / 高级面板 / 设置
- M3 硬件编码器 scaffold：VideoToolbox HEVC Main10，HDR10 MDCV + CLL SEI 透传
  （NAL 写出回调是 scaffold —— 需要真实片源打通）
- M4 软件编码器：x265 2-pass + HDR10 完整参数（master-display/max-cll/
  colorprim/transfer/colormatrix 等）
- M5 音频 + 字幕 + Mux：AudioTrackPlanner（智能决策 passthrough / downmix /
  AAC）、Dolby Pro Logic II 下混、SubtitlePlanner（图形字幕剔除），
  MP4Muxer + +faststart
- M6 队列 + 通知：串行 TranscodeQueue，失败自动跳过，UNUserNotification + Dock 进度
- M8 签名/公证脚本：`codesign.sh` + `notarize.sh`（代码已写，未执行）

### Tests
60 个单元测试，全部通过（BitrateBudget / Probe / HDR10 SEI / FFmpegProgressParser /
PreAnalyzer / SegmentLookup / X265Options / AudioTrackPlanner / DownmixMatrix /
SubtitlePlanner / MP4Muxer / TranscodeQueue / Smoke）。

### 已知限制 / 未完成
- `HardwareEncoder.encode` 的 VT 压缩回调里 NAL 写文件还没打通，运行到真实
  片源会得到空的 raw HEVC —— M3 需要跟一次真实 HDR10 片源来收口
- 内嵌 ffmpeg + libx265 二进制尚未构建（`Scripts/build-ffmpeg.sh` 已就位，
  未在本地跑过；跑完产物放到 `Cinch/Resources/`，并在 `project.yml` 的
  `resources:` 里取消注释）
- M7 端到端测试：需要真实 4K HDR10 片源 + VMAF 工具链，手工跑 `DESIGN.md §9.3`
- M8 签名/公证脚本写好了，没有 Developer ID 和 notary 凭证，未在本地跑过
