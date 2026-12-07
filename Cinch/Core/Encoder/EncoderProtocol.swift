import Foundation

protocol Encoder: Sendable {
    /// Number of passes this encoder makes over the input (1 for VT, 2 for x265 ABR).
    static var totalPasses: Int { get }

    /// Encodes the video stream per `budget`. Writes a raw HEVC `.hevc` file;
    /// `MP4Muxer` is responsible for combining it with audio and subtitles later.
    /// Returns the path of that raw stream.
    func encode(
        job: TranscodeJob,
        budget: EncodeBudget,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL
}
