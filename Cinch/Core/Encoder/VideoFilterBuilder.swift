import Foundation

/// Builds the ffmpeg `-vf` filter chain for an encoder: burn-in external subtitles
/// (if any) → scale (if any).  Returns `nil` when no filters are needed.
enum VideoFilterBuilder {
    static func filterChain(
        subtitlePlan: SubtitlePlan,
        scaleFilter: String?
    ) -> String? {
        var parts: [String] = []
        if case .burnIn(let url) = subtitlePlan.externalSubtitle {
            parts.append("subtitles=\(escape(url.path))")
        }
        if let scaleFilter {
            parts.append(scaleFilter)
        }
        return parts.isEmpty ? nil : parts.joined(separator: ",")
    }

    /// Wraps the value in single quotes with the escapes ffmpeg's filter parser
    /// expects: literal `\` → `\\`, literal `'` → `'\''`.
    ///
    /// Everything else (spaces, `:`, parens, UTF-8) is passed through unchanged
    /// because the single quotes already protect it.
    static func escape(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }
}
