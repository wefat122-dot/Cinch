import Foundation

// Usage: cinch-run <input> <legacy|fast|cq|precise> <targetMB> <out.mp4>
// Runs a full TranscodeSession and prints "RESULT seconds=<s> bytes=<n>" as the last line.

@main
struct CinchRun {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count == 5, let targetMB = Int(args[3]) else {
            FileHandle.standardError.write(Data("usage: cinch-run <input> <legacy|fast|cq|precise> <targetMB> <out.mp4>\n".utf8))
            exit(2)
        }
        let inputURL = URL(fileURLWithPath: args[1])
        let mode = args[2]
        let outURL = URL(fileURLWithPath: args[4])
        do {
            let encoder: any Encoder
            let tier: EncoderTier
            switch mode {
            case "legacy": encoder = VideoToolboxFFmpegEncoder(); tier = .fast
            case "fast":
                encoder = FallbackEncoder(primary: ConstantQualityEncoder(), fallback: VideoToolboxFFmpegEncoder())
                tier = .fast
            case "cq": encoder = ConstantQualityEncoder(); tier = .fast  // no fallback: failures surface
            case "precise": encoder = SoftwareEncoder(); tier = .precise
            default: throw NSError(domain: "cinch-run", code: 2,
                                   userInfo: [NSLocalizedDescriptionKey: "unknown mode \(mode)"])
            }
            let m = try await Probe.probe(url: inputURL)
            let audioPlan = AudioTrackPlanner.plan(m.audioTracks)
            let subtitlePlan = SubtitlePlanner.plan(m.subtitleTracks)
            let file = MediaFile(url: inputURL, metadata: m, state: .ready,
                                 audioPlan: audioPlan, subtitlePlan: subtitlePlan)
            try? FileManager.default.removeItem(at: outURL)
            let job = TranscodeJob(input: file, outputURL: outURL, tier: tier,
                                   targetSizeMB: targetMB, audioPlan: audioPlan,
                                   subtitlePlan: subtitlePlan)
            let start = Date()
            _ = try await TranscodeSession(encoder: encoder).run(job: job) { _ in }
            let seconds = Date().timeIntervalSince(start)
            let bytes = (try FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? Int) ?? 0
            print(String(format: "RESULT seconds=%.2f bytes=%d", seconds, bytes))
        } catch {
            FileHandle.standardError.write(Data("ERROR \(error)\n".utf8))
            exit(1)
        }
    }
}
