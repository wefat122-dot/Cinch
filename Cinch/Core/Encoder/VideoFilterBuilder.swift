import Foundation

/// Builds the ffmpeg `-vf` filter chain for an encoder: burn-in external subtitles
/// (if any, text formats in `BurnInSubtitleStyle`) → scale (if any).  Returns `nil` when no filters are needed.
///
/// Both the filter string and any extra paths that need to live past the call
/// are returned – callers clean them up after ffmpeg exits.
struct VideoFilterChain {
    let filter: String
    /// Temp files (hardlinks/copies) the chain depends on. Delete after the
    /// ffmpeg process exits.
    let tempFiles: [URL]
}

enum VideoFilterBuilder {
    /// 10-bit input preserves HDR10 through burn-in; 8-bit input passes through
    /// its native format. The outer `format=` keeps libx265 from downgrading to
    /// yuv420p when the `subtitles` filter chooses.
    ///
    /// `timeOffset` is the single-run timestamp of a chunk's first frame, which the chunk encode puts
    /// at PTS 0; `subtitles` is wrapped in `setpts` shifts that put it back on single-run time.
    static func filterChain(
        subtitlePlan: SubtitlePlan,
        scaleFilter: String?,
        pixelFormat: String? = nil,
        video: VideoStream? = nil,
        timeOffset: TimeInterval = 0
    ) -> VideoFilterChain? {
        var parts: [String] = []
        var temps: [URL] = []

        if case .burnIn(let url) = subtitlePlan.externalSubtitle {
            let safe = (try? Self.makeASCIIPath(for: url)) ?? url
            if safe != url { temps.append(safe) }
            var filter = "subtitles=filename=\(escape(safe.path))"
            if BurnInSubtitleStyle.appliesTo(url, assUsesDefaultStyle: subtitlePlan.assUsesDefaultStyle) {
                let height = BurnInSubtitleStyle.isASS(url)
                    ? BurnInSubtitleStyle.scriptHeight(ofASS: url)
                    : BurnInSubtitleStyle.scriptHeight
                let style = BurnInSubtitleStyle.forceStyle(for: video, scriptHeight: height)
                filter += ":force_style=\(escape(style))"
            }
            if timeOffset > 0 {
                let offset = String(format: "%.6f", timeOffset)
                parts.append("setpts=PTS+\(offset)/TB")
                parts.append(filter)
                parts.append("setpts=PTS-\(offset)/TB")
            } else {
                parts.append(filter)
            }
        }
        if let scaleFilter {
            parts.append(scaleFilter)
        }
        if let pixelFormat, !parts.isEmpty {
            parts.append("format=\(pixelFormat)")
        }

        guard !parts.isEmpty else { return nil }
        return VideoFilterChain(filter: parts.joined(separator: ","), tempFiles: temps)
    }

    /// Wraps the value in single quotes with the escapes ffmpeg's filter parser
    /// expects: literal `\` → `\\`, literal `'` → `'\''`.
    static func escape(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    /// Mirror the given file at an ASCII-only path so ffmpeg's filtergraph
    /// tokenizer (which treats `[`, `:`, `,` specially even inside quotes in
    /// some versions) never sees the awkward characters.
    static func makeASCIIPath(for source: URL) throws -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("Cinch/subs", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = source.pathExtension.isEmpty ? "sub" : source.pathExtension
        let safe = dir.appendingPathComponent("\(UUID().uuidString).\(ext)")
        // Hardlink first (zero copy, same filesystem); fall back to copy across volumes.
        do {
            try FileManager.default.linkItem(at: source, to: safe)
        } catch {
            try FileManager.default.copyItem(at: source, to: safe)
        }
        return safe
    }
}
