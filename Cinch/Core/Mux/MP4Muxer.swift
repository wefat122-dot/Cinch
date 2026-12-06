import Foundation

/// Audio + subtitle tracks already converted for MP4, written before the video is
/// encoded. Doing this first means
///   - the video budget uses their real size instead of an estimate, and
///   - a broken subtitle file or audio track fails in seconds, not after hours of encoding.
struct PreparedTracks: Hashable, Sendable {
    let url: URL
    /// Start of the earliest track relative to the source's start, so a late
    /// audio start survives the second mux.
    let startOffset: TimeInterval
    let bytes: Int64
}

/// Builds the two ffmpeg invocations that assemble the final `.mp4`:
///   1. `buildTrackArguments`: source (+ external .srt) → audio/subtitle-only MP4
///   2. `buildFinalArguments`: raw HEVC from the encoder + those tracks → output
enum MP4Muxer {
    // MARK: - Stage 1: tracks

    /// `nil` when nothing besides video would be written (ffmpeg refuses an
    /// output without streams).
    static func buildTrackArguments(
        sourceURL: URL,
        outputURL: URL,
        audioPlan: [AudioTrackPlan],
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack]
    ) -> [String]? {
        var args: [String] = ["-y", "-hide_banner", "-i", sourceURL.path]

        if case .embedSoft(let url) = subtitlePlan.externalSubtitle {
            args.append(contentsOf: ["-i", url.path])
        }

        var outputAudioIndex = 0
        for plan in audioPlan where plan.include {
            let a = outputAudioIndex
            args.append(contentsOf: ["-map", "0:a:\(plan.source.index)"])
            switch AudioTrackPlanner.effectiveAction(for: plan) {
            case .passthrough:
                args.append(contentsOf: ["-c:a:\(a)", "copy"])
            case .downmixDolbyStereo:
                args.append(contentsOf: [
                    "-c:a:\(a)", "ac3", "-b:a:\(a)", "192k",
                    "-filter:a:\(a)", DownmixMatrix.proLogicIIFilter
                ])
            case .downmixDolby51:
                args.append(contentsOf: [
                    "-c:a:\(a)", "ac3", "-b:a:\(a)", "640k",
                    "-filter:a:\(a)", DownmixMatrix.surround51Filter
                ])
            case .transcodeAAC(let kbps):
                args.append(contentsOf: ["-c:a:\(a)", "aac", "-b:a:\(a)", "\(kbps)k"])
            }
            if let lang = plan.source.language {
                args.append(contentsOf: ["-metadata:s:a:\(a)", "language=\(lang)"])
            }
            outputAudioIndex += 1
        }

        var outputSubtitleIndex = 0
        if subtitlePlan.includeEmbedded {
            for sub in SubtitlePlanner.includedTracks(from: subtitleTracks) {
                let s = outputSubtitleIndex
                args.append(contentsOf: ["-map", "0:s:\(sub.index)", "-c:s:\(s)", "mov_text"])
                if let lang = sub.language {
                    args.append(contentsOf: ["-metadata:s:s:\(s)", "language=\(lang)"])
                }
                outputSubtitleIndex += 1
            }
        }
        if case .embedSoft = subtitlePlan.externalSubtitle {
            args.append(contentsOf: ["-map", "1:s:0", "-c:s:\(outputSubtitleIndex)", "mov_text"])
            outputSubtitleIndex += 1
        }

        guard outputAudioIndex + outputSubtitleIndex > 0 else { return nil }
        args.append(contentsOf: ["-f", "mp4", outputURL.path])
        return args
    }

    // MARK: - Stage 2: final

    static func buildFinalArguments(
        videoURL: URL,
        frameRate: Double,
        tracks: PreparedTracks?,
        outputURL: URL,
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack]
    ) -> [String] {
        var args: [String] = ["-y", "-hide_banner"]
        // The raw stream has no timestamps; stamp it at the rate the encoder resampled to.
        args.append(contentsOf: ["-r", String(frameRate), "-i", videoURL.path])
        if let tracks {
            if tracks.startOffset > 0.0005 {
                args.append(contentsOf: ["-itsoffset", String(format: "%.6f", tracks.startOffset)])
            }
            args.append(contentsOf: ["-i", tracks.url.path])
        }

        // AVFoundation only plays HEVC-in-MP4 tagged `hvc1`; ffmpeg defaults to `hev1`.
        args.append(contentsOf: ["-map", "0:v:0", "-c:v:0", "copy", "-tag:v:0", "hvc1"])
        if tracks != nil {
            args.append(contentsOf: ["-map", "1:a?", "-map", "1:s?", "-c:a", "copy", "-c:s", "copy"])
            args.append(contentsOf: subtitleDispositions(subtitlePlan: subtitlePlan, subtitleTracks: subtitleTracks))
        }

        args.append(contentsOf: ["-movflags", "+faststart"])
        // Explicit format: the session writes to a `.part` path first.
        args.append(contentsOf: ["-f", "mp4", outputURL.path])
        return args
    }

    static func subtitleDispositions(
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack]
    ) -> [String] {
        let embedded = subtitlePlan.includeEmbedded
            ? SubtitlePlanner.includedTracks(from: subtitleTracks) : []
        var args: [String] = []
        if case .embedSoft = subtitlePlan.externalSubtitle {
            // The imported file is what the user wants to see; switch the rest off.
            for index in embedded.indices {
                args.append(contentsOf: ["-disposition:s:\(index)", "0"])
            }
            args.append(contentsOf: ["-disposition:s:\(embedded.count)", "default"])
        } else {
            for index in embedded.indices {
                let isDefault = subtitlePlan.defaultLanguage != nil
                    && embedded[index].language == subtitlePlan.defaultLanguage
                    && !embedded[..<index].contains { $0.language == subtitlePlan.defaultLanguage }
                args.append(contentsOf: ["-disposition:s:\(index)", isDefault ? "default+forced" : "0"])
            }
        }
        return args
    }
}
