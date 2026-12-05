# Changelog

以下按更新日期倒序记录。每次发布新改动时，补丁版本号递增一位。

## [0.0.6] – 2026-12-06 · Apple 设备播放、可靠停止与界面重做（构建 9）

- 输出的 MP4 标记为 `hvc1`，QuickTime、iPhone、Apple TV 可以直接播放。
- 快速档保留 HDR10 静态元数据（mastering display、MaxCLL/MaxFALL）。源文件只在画面帧里携带这些信息时也能识别。
- "停止"会立即结束 ffmpeg，未完成的输出和中间文件全部清理。精准档不再残留数 GB 的 x265 统计文件。正在转码时退出 App 会先确认，并结束所有子进程。
- 转码过程中可以安全移除排队中的文件，之后加入的文件会自动排队。
- 界面重做：
  - 单窗口；工具栏用于添加视频、清除已完成；底部栏设置编码档位、目标体积和保存位置。
  - 新增"转码"菜单：开始 ⌘R、停止 ⌘.、切换档位、清除已完成 ⌘K；添加视频 ⌘O。
  - 文件卡片按状态显示操作（重试、在 Finder 中显示）；输出设置默认收起，并显示摘要。
  - 显示预计视频码率；码率偏低或目标体积大于源文件时给出提示。
  - 目标体积按 Finder 的十进制 GB 显示。
  - 设置窗口可选择保存位置和完成通知。
  - 支持在 Finder 里用"打开方式"把视频交给 Cinch。
- 98 个测试通过，包括用真实 ffmpeg 跑的快速档、精准档和停止的端到端测试。

## [0.0.5] – 2026-12-04 · 精准档稳定性与诊断（构建 8）

- 转码失败时把 ffmpeg 命令和错误输出写入 `~/Library/Logs/Cinch/`，文件行显示错误摘要，并可打开日志。
- 精准档将 x265 码率分区合并到最多 128 段，修复 3 小时片源因参数过长而失败。
- 外挂字幕选择"烧录"后真正写入画面：字幕先链接到纯英文路径再交给 ffmpeg，并保持 10-bit 输出。
- 内嵌 ffmpeg 启用 libass（字幕烧录需要），x265 改为 8/10/12-bit 多位深构建，HDR10 不再被降为 8-bit。
- 修复分析与编码阶段帧率显示停在 0.0 fps。
- 76 个测试通过。

## [0.0.4] – 2026-12-01 · 场景细节保留

- 预分析每秒采样四帧，同时评估静态纹理、运动和镜头切换。
- 精准档将分段码率权重应用到 x265 两遍编码，兼顾复杂场景与全片码率预算。
- 新增静态纹理评分回归测试，62 个测试通过。

## [0.0.3] – 2026-12-01 · 文件探测优化

- 探测时同步读取输出和错误信息，避免多音轨、多字幕或多章节文件卡住。
- MP4、MOV、MKV 等常见格式优先快速探测，元数据不足时回退到常规探测。
- 新增大输出量回归测试，61 个测试通过。

## [0.0.2] – 2026-12-01 · 布局、轨道选择与输出分辨率（`54ff684`）

- 放大窗口时，文件标题和转码状态文字随之放大，进度条加粗并使用卡片宽度。
- 文件卡片直接显示音轨、字幕和分辨率设置。音轨下拉菜单支持单选或多选，并可逐轨设置处理方式。
- 快速档和精准档均支持原始、720p、1080p、1440p 和 2160p 分辨率上限，按原画面比例缩小。
- 外挂字幕软封装为 MP4 `tx3g` 字幕并设为默认轨，内嵌文字字幕仍可切换。已用样片检查封装结果，iPhone 真机播放待验证。
- 60 个单元测试通过。

## 2026-11-30 · 分阶段进度（`ec84bd7`）

- 文件行显示分析、编码道次与封装阶段，提供百分比、帧率和媒体时间码。

## 2026-11-30 · 转码状态与取消（`7f8bf57`）

- 转码任务直接更新文件行的进度、完成和失败状态。
- 开始按钮在转码时切换为取消按钮。

## 2026-11-30 · 本地转码与轨道设置（`c48e01c`）

- 添加文件后自动探测媒体信息，展开文件行可管理音轨和字幕。
- 支持音轨直通、立体声、5.1 或 AAC，以及文本字幕软封装。
- 将 FFmpeg 和 FFprobe 打包进应用。快速档使用 FFmpeg 的 VideoToolbox HEVC 编码，精准档使用 x265 两遍编码。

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
