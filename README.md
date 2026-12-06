# Cinch

> macOS 上的 4K HDR 视频转码工具。拖入视频 → 滑一下目标体积 → 得到 ≤5GB 的 HDR10 MP4，画质接近原片。

**状态**：开发中（v0.0.10） · **目标平台**：macOS 15+ (Apple Silicon only)

---

## 这是什么

一个**只做一件事**的视频转码工具：

- 把 4K HDR 流媒体片源（15-25GB）压到 5GB 以内
- 画质尽量接近原片
- HDR10 效果完整保留
- 输出 MP4，所有 Apple 设备原生播放
- 界面只有一个滑块和一个按钮

和 HandBrake 的区别：HandBrake 参数太多容易选错。Cinch 把所有选择内置为正确默认，用户只需要拖文件 + 选体积。

## 核心能力

| | |
|---|---|
| 容器 | MP4 |
| 视频编码 | HEVC 10-bit Main10 |
| HDR | HDR10（含静态元数据透传） |
| 两档编码 | 快速（VideoToolbox 硬件编码，平均码率）<br>精准（x265 slow 两遍编码，按场景复杂度分配码率） |
| 音频智能 | TrueHD/Atmos、无损 DTS 自动降混为 Dolby 立体声；有损 DTS 转 AC-3 5.1；只保留 Apple 设备能播放的格式 |
| 字幕 | 内嵌文本字幕保留，外挂字幕可软封装或烧录（GBK/Big5 自动转码；烧录默认黑体、白字黑边、字号自适应，ASS 可选用） |
| 批量 | 支持队列，串行处理，失败自动跳过，可随时停止 |
| 体积控制 | 先处理音轨字幕、按实际剩余体积分配视频码率；编码后校验，超标自动重编一次 |

## 技术栈

- Swift 6 + SwiftUI
- AVFoundation + VideoToolbox（硬件编码）
- 内嵌 ffmpeg 7.1 + libx265（8/10/12-bit）+ libass，约 31MB；目前动态链接 Homebrew 的 libass，需在装有 Homebrew 依赖的 Mac 上运行
- xcodegen 管理 Xcode 项目配置

## 快速开始（开发者）

> 需要 macOS 15+、Xcode 16+、Apple Silicon Mac

```bash
# 1. 克隆
git clone https://github.com/wefat122-dot/cinch.git
cd cinch

# 2. 安装 xcodegen
brew install xcodegen

# 3. 构建内嵌 ffmpeg（只需做一次，产物会提交回仓库）
bash Scripts/build-ffmpeg.sh

# 4. 生成 Xcode 项目
xcodegen generate

# 5. 打开并运行
open Cinch.xcodeproj
# 在 Xcode 里 ⌘R
```

## 完整设计

详见 [`DESIGN.md`](./DESIGN.md)。

## 路线图

- [x] M0 — 设计文档
- [x] M0 — 项目脚手架
- [x] M1 — 探测 + 预分析
- [x] M2 — 码率预算 + UI 骨架
- [x] M3 — 硬件编码器（scaffold；NAL 写出还需真机片源验证）
- [x] M4 — 软件编码器
- [x] M5 — 音频 + 字幕 + Mux
- [x] M6 — 队列 + 通知
- [ ] M7 — 端到端测试（阻塞：需要真实 4K HDR10 片源 + VMAF 工具链）
- [ ] M8 — 签名 + 分发 → v0.1.0（脚本就位；阻塞：Developer ID + notary 凭证）

## 许可

私有项目，自用。
