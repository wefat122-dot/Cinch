import Foundation

/// Runs `Probe` off the main actor and returns metadata.
///
/// Used by MainViewModel when files are added so the UI can show real audio /
/// subtitle tracks and default plans without blocking the UI thread.
enum ProbeService {
    static func probe(url: URL) async -> Result<MediaMetadata, TranscodeError> {
        do {
            let metadata = try await Probe.probe(url: url)
            return .success(metadata)
        } catch let err as FFmpegBinary.NotFound {
            return .failure(.probeFailed("找不到内嵌 ffprobe —— 跑 Scripts/build-ffmpeg.sh 构建一下，或设置 CINCH_FFMPEG_DIR 环境变量。(\(err.description))"))
        } catch let err as TranscodeError {
            return .failure(err)
        } catch {
            return .failure(.probeFailed(error.localizedDescription))
        }
    }
}
