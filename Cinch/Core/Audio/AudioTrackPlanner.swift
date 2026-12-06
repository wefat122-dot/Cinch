import Foundation

/// Decides default per-audio-track action: passthrough / downmix / transcode.
///
/// Rules:
/// - commentary tracks: kept but unticked by default (user decides)
/// - TrueHD, lossless DTS (DTS-HD MA / DTS:X), E-AC-3 Atmos: downmix to Dolby stereo
/// - lossy multichannel DTS: AC-3 5.1 (Apple devices can't decode DTS)
/// - codecs Apple plays from MP4 (AAC, AC-3, E-AC-3, ALAC, FLAC, MP3): passthrough
/// - anything else: transcode to AAC 256k
enum AudioTrackPlanner {
    /// Codecs that are both muxable into MP4 and decodable on iPhone / Apple TV / Mac.
    static let appleCompatibleCodecs: Set<String> = ["aac", "ac3", "eac3", "alac", "flac", "mp3"]

    static func canPassthrough(_ track: AudioTrack) -> Bool {
        appleCompatibleCodecs.contains(track.codec)
    }

    static func canMake51(_ track: AudioTrack) -> Bool {
        track.channels >= 6
    }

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
            if isLosslessDTS(track) { return .downmixDolbyStereo }
            return canMake51(track) ? .downmixDolby51 : .transcodeAAC(bitrate: 256)
        default:
            return canPassthrough(track) ? .passthrough : .transcodeAAC(bitrate: 256)
        }
    }

    /// The action that will actually run: a passthrough the MP4 / Apple players
    /// can't handle, or a 5.1 "upmix" of a stereo source, is replaced here so a
    /// manual choice in the UI can never produce a broken or silent file.
    static func effectiveAction(for plan: AudioTrackPlan) -> AudioTrackPlan.Action {
        let track = plan.source
        switch plan.action {
        case .passthrough where !canPassthrough(track):
            return canMake51(track) ? .downmixDolby51 : .transcodeAAC(bitrate: 256)
        case .downmixDolby51 where !canMake51(track):
            return .transcodeAAC(bitrate: 256)
        default:
            return plan.action
        }
    }

    static func isLosslessDTS(_ track: AudioTrack) -> Bool {
        let profile = track.profile?.lowercased() ?? ""
        if profile.contains("hd ma") || profile.contains("hd hra") || profile.contains("dts:x") { return true }
        return (track.bitrate ?? 0) > 1_600_000
    }
}
