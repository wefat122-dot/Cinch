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
        colorMatrix: String? = "bt2020nc",
        frameRate: Double? = nil
    ) -> String {
        var parts: [String] = []
        parts.append("pass=\(pass)")
        parts.append("stats=\(statsFile.path)")
        parts.append("bitrate=\(curve.avgBitrate / 1000)")               // x265 expects kbps
        parts.append("vbv-maxrate=\(curve.vbvMaxrate / 1000)")
        parts.append("vbv-bufsize=\(curve.vbvBufsize / 1000)")

        if let frameRate, let zones = bitrateZones(curve: curve, frameRate: frameRate) {
            parts.append("zones=\(zones)")
        }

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

    /// Cap on zones per x265 command. Both macOS `ARG_MAX` (~256 KB) and x265's
    /// own CLI buffer blow up long before thousands of zones, so we merge
    /// consecutive segments into at most `maxZones` groups.
    static let maxZones = 128

    static func bitrateZones(curve: BitrateCurve, frameRate: Double) -> String? {
        guard frameRate.isFinite, frameRate > 0, curve.avgBitrate > 0,
              curve.segments.count > 1 else { return nil }

        let groups = Self.mergeAdjacentSegments(curve.segments, into: maxZones)
        let avg = Double(curve.avgBitrate)
        let zones = groups.compactMap { group -> String? in
            let firstFrame = Int((group.start * frameRate).rounded())
            let endFrame = Int((group.end * frameRate).rounded())
            guard endFrame > firstFrame else { return nil }
            let factor = group.bitrate / avg
            let weight = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), factor)
            return "\(firstFrame),\(endFrame - 1),b=\(weight)"
        }
        return zones.isEmpty ? nil : zones.joined(separator: "/")
    }

    private struct MergedZone {
        let start: TimeInterval
        let end: TimeInterval
        let bitrate: Double      // duration-weighted average
    }

    private static func mergeAdjacentSegments(
        _ segments: [BitrateSegment],
        into maxCount: Int
    ) -> [MergedZone] {
        guard segments.count > maxCount else {
            return segments.map { MergedZone(start: $0.start, end: $0.end, bitrate: Double($0.bitrate)) }
        }
        let step = (segments.count + maxCount - 1) / maxCount
        var merged: [MergedZone] = []
        var i = 0
        while i < segments.count {
            let end = min(i + step, segments.count)
            let slice = segments[i..<end]
            var totalDuration = 0.0
            var weightedBits = 0.0
            for s in slice {
                let dur = s.end - s.start
                totalDuration += dur
                weightedBits += Double(s.bitrate) * dur
            }
            guard totalDuration > 0 else { i = end; continue }
            merged.append(.init(
                start: slice.first!.start,
                end: slice.last!.end,
                bitrate: weightedBits / totalDuration
            ))
            i = end
        }
        return merged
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
        frameRate: Double? = nil,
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
        if let frameRate { args.append(contentsOf: ["-fps_mode", "cfr", "-r", String(frameRate)]) }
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
