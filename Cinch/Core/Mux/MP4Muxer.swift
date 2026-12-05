import Foundation

/// Assembles the final `.mp4` from:
///   - raw HEVC elementary stream from the encoder
///   - audio tracks of the original source (passthrough or downmixed)
///   - text subtitles of the original source (graphical ones dropped)
///
/// Also handles an external .srt track: soft-embed or burn-in.
enum MP4Muxer {
    static func buildArguments(
        videoURL: URL,
        frameRate: Double,
        sourceURL: URL,
        outputURL: URL,
        audioPlan: [AudioTrackPlan],
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack]
    ) -> [String] {
        var args: [String] = ["-y", "-hide_banner"]

        args.append(contentsOf: ["-r", String(frameRate), "-i", videoURL.path])
        args.append(contentsOf: ["-i", sourceURL.path])

        // External subtitle input as #2 (if any)
        if case .embedSoft(let url) = subtitlePlan.externalSubtitle {
            args.append(contentsOf: ["-i", url.path])
        }

        // Video: from the encoded raw HEVC (input #0), copy. AVFoundation only plays
        // HEVC-in-MP4 tagged `hvc1`; ffmpeg defaults to `hev1` on stream copy.
        args.append(contentsOf: ["-map", "0:v:0", "-c:v:0", "copy", "-tag:v:0", "hvc1"])

        // Audio: each included plan takes the matching stream from input #1.
        var outputAudioIndex = 0
        for plan in audioPlan where plan.include {
            let srcIndex = plan.source.index
            args.append(contentsOf: ["-map", "1:a:\(srcIndex)"])
            switch plan.action {
            case .passthrough:
                args.append(contentsOf: ["-c:a:\(outputAudioIndex)", "copy"])
            case .downmixDolbyStereo:
                args.append(contentsOf: [
                    "-c:a:\(outputAudioIndex)", "ac3",
                    "-b:a:\(outputAudioIndex)", "192k",
                    "-ac:a:\(outputAudioIndex)", "2",
                    "-filter:a:\(outputAudioIndex)", DownmixMatrix.proLogicIIFilter
                ])
            case .downmixDolby51:
                args.append(contentsOf: [
                    "-c:a:\(outputAudioIndex)", "ac3",
                    "-b:a:\(outputAudioIndex)", "640k",
                    "-ac:a:\(outputAudioIndex)", "6"
                ])
            case .transcodeAAC(let kbps):
                args.append(contentsOf: [
                    "-c:a:\(outputAudioIndex)", "aac",
                    "-b:a:\(outputAudioIndex)", "\(kbps)k"
                ])
            }
            if let lang = plan.source.language {
                args.append(contentsOf: ["-metadata:s:a:\(outputAudioIndex)", "language=\(lang)"])
            }
            outputAudioIndex += 1
        }

        // Subtitles: embedded text tracks, dropped graphical ones.
        var outputSubtitleIndex = 0
        if subtitlePlan.includeEmbedded {
            for sub in SubtitlePlanner.includedTracks(from: subtitleTracks) {
                args.append(contentsOf: ["-map", "1:s:\(sub.index)"])
                args.append(contentsOf: ["-c:s:\(outputSubtitleIndex)", "mov_text"])
                if let lang = sub.language {
                    args.append(contentsOf: ["-metadata:s:s:\(outputSubtitleIndex)", "language=\(lang)"])
                }
                outputSubtitleIndex += 1
            }
        }

        if case .embedSoft = subtitlePlan.externalSubtitle {
            // Explicitly enable the imported subtitle instead of inheriting the
            // source container's default track selection.
            for index in 0..<outputSubtitleIndex {
                args.append(contentsOf: ["-disposition:s:\(index)", "-default"])
            }
            args.append(contentsOf: [
                "-map", "2:s:0",
                "-c:s:\(outputSubtitleIndex)", "mov_text",
                "-disposition:s:\(outputSubtitleIndex)", "default"
            ])
        } else if let defaultLang = subtitlePlan.defaultLanguage,
                  let defaultOutIdx = Self.firstOutputIndex(
                    matchingLanguage: defaultLang,
                    subtitlePlan: subtitlePlan,
                    subtitleTracks: subtitleTracks
                  ) {
            args.append(contentsOf: ["-disposition:s:\(defaultOutIdx)", "default+forced"])
        }

        args.append("-movflags")
        args.append("+faststart")

        // Explicit format: the session writes to a `.part` path first.
        args.append(contentsOf: ["-f", "mp4", outputURL.path])
        return args
    }

    private static func firstOutputIndex(
        matchingLanguage lang: String,
        subtitlePlan: SubtitlePlan,
        subtitleTracks: [SubtitleTrack]
    ) -> Int? {
        var idx = 0
        if subtitlePlan.includeEmbedded {
            for sub in SubtitlePlanner.includedTracks(from: subtitleTracks) {
                if sub.language == lang { return idx }
                idx += 1
            }
        }
        return nil
    }
}
