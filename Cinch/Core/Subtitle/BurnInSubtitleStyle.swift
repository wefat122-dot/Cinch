import Foundation

/// Default look for burned-in text subtitles (.srt / .vtt …): Heiti, white with a
/// black outline, sized from the picture.
///
/// ffmpeg converts text subtitles to ASS with a 384×288 script canvas and libass
/// scales that canvas to the frame height, so sizes below are in those script units.
///
/// `.ass` / `.ssa` files are left alone: their styles (positions, karaoke, signs)
/// are the author's design and a blanket override would break them.
enum BurnInSubtitleStyle {
    /// macOS "黑体-简". Bold picks the Medium face; Light is too thin over video.
    static let fontName = "Heiti SC"

    /// Script canvas height ffmpeg gives converted text subtitles.
    static let scriptHeight = 288.0

    /// Text height as a fraction of the screen the video is watched on.
    static let screenHeightFraction = 0.05
    /// Upper bound as a fraction of the frame width, so portrait video still
    /// fits roughly 20 characters per line.
    static let maxWidthFraction = 0.05
    /// Outline thickness relative to the font size.
    static let outlineRatio = 0.075

    static func appliesTo(_ url: URL) -> Bool {
        !["ass", "ssa"].contains(url.pathExtension.lowercased())
    }

    /// `force_style` value for ffmpeg's `subtitles` filter.
    static func forceStyle(for video: VideoStream?) -> String {
        let size = fontSize(width: video?.width ?? 3840, height: video?.height ?? 2160)
        // Untagged 10-bit is treated as PQ, like the encoders do when they tag the output.
        let transfer = video?.colorTransfer ?? ((video?.bitDepth ?? 10) >= 10 ? "smpte2084" : nil)
        let white = whiteLevel(transfer: transfer)
        return [
            "FontName=\(fontName)",
            "Bold=1",
            "FontSize=\(format(size))",
            "PrimaryColour=&H00\(white)\(white)\(white)",
            "OutlineColour=&H00000000",
            "BackColour=&H00000000",
            "BorderStyle=1",
            "Outline=\(format(size * outlineRatio))",
            "Shadow=0",
        ].joined(separator: ",")
    }

    /// Size in script units. The reference is the height of the 16:9 screen the
    /// frame is shown on: a 2.39:1 film is letterboxed, so its text is sized like a
    /// 16:9 one rather than shrunk with the shorter frame; 4:3 is pillarboxed and
    /// uses its own height.
    static func fontSize(width: Int, height: Int) -> Double {
        guard width > 0, height > 0 else { return 14.4 }
        let w = Double(width), h = Double(height)
        let screenHeight = max(h, w * 9 / 16)
        let pixels = min(screenHeight * screenHeightFraction, w * maxWidthFraction)
        return pixels / h * scriptHeight
    }

    /// Code value for "white". In HDR the full code value is 10 000 nits (PQ) and
    /// would glare; use the BT.2408 reference white instead (203 nits ≈ 58 % PQ,
    /// 75 % HLG). SDR keeps full white.
    static func whiteLevel(transfer: String?) -> String {
        switch transfer {
        case "smpte2084": "94"
        case "arib-std-b67": "BF"
        default: "FF"
        }
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
