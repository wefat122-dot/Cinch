import Foundation

protocol Encoder: Sendable {
    /// Encodes the video stream per `curve`. Writes a raw HEVC `.hevc` file;
    /// `MP4Muxer` is responsible for combining it with audio and subtitles later.
    /// Returns the path of that raw stream.
    func encode(
        job: TranscodeJob,
        curve: BitrateCurve,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL
}
