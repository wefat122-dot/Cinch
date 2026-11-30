import Foundation

/// Decides default per-audio-track action: passthrough / downmix / transcode.
///
/// Rules (v1):
/// - commentary tracks: kept but unticked by default (user decides)
/// - TrueHD, DTS-HD MA (DTS with huge bitrate), TrueHD/Atmos: downmix to Dolby stereo
/// - EAC3 with Atmos flag: downmix; plain EAC3: passthrough
/// - AC3, AAC, Opus, FLAC: passthrough
/// - anything else: transcode to AAC 256k
enum AudioTrackPlanner {
    static func plan(_ tracks: [AudioTrack]) -> [AudioTrackPlan] {
        tracks.map { track in
            let action = defaultAction(for: track)
            let include = !track.isCommentary
            return AudioTrackPlan(source: track, include: include, action: action)
        }
    }

    static func defaultAction(for track: AudioTrack) -> AudioTrackPlan.Action {
        switch track.codec {
        case "truehd", "mlp":
            return .downmixDolbyStereo
        case "eac3":
            return track.isAtmos ? .downmixDolbyStereo : .passthrough
        case "dts":
            if (track.bitrate ?? 0) > 1_000_000 {
                return .downmixDolbyStereo
            }
            return .passthrough
        case "ac3", "aac", "opus", "flac":
            return .passthrough
        default:
            return .transcodeAAC(bitrate: 256)
        }
    }
}
