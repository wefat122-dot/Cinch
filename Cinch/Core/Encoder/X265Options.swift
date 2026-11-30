import Foundation

/// Builds the `-x265-params "k=v:k=v:…"` string from a BitrateCurve + optional HDR10 metadata.
///
/// All params that control a single run of x265 are centralized here so tests can pin them.
enum X265Options {
    enum Preset: String {
        case medium, slow, slower, veryslow
    }

    struct Build {
        let preset: Preset
        let pixelFormat: String        // e.g. "yuv420p10le"
    }

    static func params(
        pass: Int,
        statsFile: URL,
        curve: BitrateCurve,
        hdr10: HDR10Metadata?,
        colorPrimaries: String? = "bt2020",
        colorTransfer: String? = "smpte2084",
        colorMatrix: String? = "bt2020nc"
    ) -> String {
        var parts: [String] = []
        parts.append("pass=\(pass)")
        parts.append("stats=\(statsFile.path)")
        parts.append("bitrate=\(curve.avgBitrate / 1000)")               // x265 expects kbps
        parts.append("vbv-maxrate=\(curve.vbvMaxrate / 1000)")
        parts.append("vbv-bufsize=\(curve.vbvBufsize / 1000)")

        if let hdr10 {
            parts.append("hdr10=1")
            parts.append("hdr10-opt=1")
            parts.append("repeat-headers=1")
            parts.append("master-display=\(hdr10.masterDisplayString)")
            if let cll = hdr10.maxCllString {
                parts.append("max-cll=\(cll)")
            }
            if let primaries = colorPrimaries { parts.append("colorprim=\(primaries)") }
            if let transfer = colorTransfer { parts.append("transfer=\(transfer)") }
            if let matrix = colorMatrix { parts.append("colormatrix=\(matrix)") }
            parts.append("range=limited")
            parts.append("chromaloc=2")
        }

        // Psychovisual tuning for live-action HDR
        parts.append("aq-mode=3")
        parts.append("aq-strength=1.0")
        parts.append("psy-rd=2.0")
        parts.append("psy-rdoq=1.0")

        return parts.joined(separator: ":")
    }

    /// The ffmpeg command-line pieces that wrap the x265 params above.
    static func ffmpegArguments(
        inputURL: URL,
        pass: Int,
        statsFile: URL,
        outputURL: URL?,
        preset: Preset = .slow,
        pixelFormat: String = "yuv420p10le",
        scaleFilter: String? = nil,
        x265Params: String
    ) -> [String] {
        var args: [String] = [
            "-y", "-hide_banner",
            "-i", inputURL.path,
            "-map", "0:v:0",
            "-c:v", "libx265",
            "-preset", preset.rawValue,
            "-pix_fmt", pixelFormat,
            "-x265-params", x265Params,
            "-an", "-sn"
        ]
        if let scaleFilter { args.append(contentsOf: ["-vf", scaleFilter]) }
        if pass == 1 {
            args.append(contentsOf: ["-f", "null", "/dev/null"])
        } else if let outputURL {
            args.append(contentsOf: ["-f", "hevc", outputURL.path])
        } else {
            args.append(contentsOf: ["-f", "null", "/dev/null"])
        }
        return args
    }
}
