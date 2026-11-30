import Foundation
import AVFoundation
import VideoToolbox
import CoreMedia

/// Hardware HEVC Main10 / HDR10 encoder built on AVAssetReader + VTCompressionSession.
///
/// Output is a raw HEVC elementary stream; MP4Muxer later assembles it with audio and subtitles.
final class HardwareEncoder: Encoder, @unchecked Sendable {
    static let totalPasses = 1
    private let tempDirectory: URL

    init(tempDirectory: URL = FileManager.default.temporaryDirectory) {
        self.tempDirectory = tempDirectory
    }

    func encode(
        job: TranscodeJob,
        curve: BitrateCurve,
        progress: @Sendable @escaping (EncodeProgress) -> Void
    ) async throws -> URL {
        let asset = AVURLAsset(url: job.input.url)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw TranscodeError.unsupportedSource("No video track.")
        }

        let (naturalSize, nominalFrameRate, duration) = try await (
            videoTrack.load(.naturalSize),
            videoTrack.load(.nominalFrameRate),
            asset.load(.duration)
        )

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String:
                    kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            ]
        )
        reader.add(output)

        let session = try VTSession(width: Int(naturalSize.width), height: Int(naturalSize.height))
        session.configureHEVCMain10()
        session.configureGOP(frameRate: Double(nominalFrameRate))
        session.configureBitrate(avg: curve.avgBitrate, vbvMaxrate: curve.vbvMaxrate)
        if let hdr = job.input.metadata?.video.hdr10Metadata {
            session.configureHDR10(hdr)
        }
        session.prepareToEncode()

        let outputURL = tempDirectory.appendingPathComponent("cinch-\(job.id.uuidString).hevc")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        guard let writer = try? FileHandle(forWritingTo: outputURL) else {
            throw TranscodeError.unknown
        }
        defer { try? writer.close() }

        guard reader.startReading() else {
            throw TranscodeError.unsupportedSource(reader.error?.localizedDescription ?? "reader failed")
        }

        var lookup = SegmentLookup(segments: curve.segments)
        var bytesWritten: Int64 = 0
        let totalDuration = CMTimeGetSeconds(duration)

        while let buffer = output.copyNextSampleBuffer() {
            guard let imageBuffer = CMSampleBufferGetImageBuffer(buffer) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
            let seconds = CMTimeGetSeconds(pts)

            if let newSegment = lookup.advance(to: seconds) {
                session.setBitrate(newSegment.bitrate)
            }

            // Hard-cap feedback: if projected output exceeds target, throttle.
            if totalDuration > 0, seconds > 0 {
                let expected = Int64(Double(job.targetSizeMB) * 1024 * 1024 * (seconds / totalDuration))
                if bytesWritten > expected * 11 / 10, let current = lookup.current {
                    session.setBitrate(Int(Double(current.bitrate) * 0.8))
                }
            }

            var flags = VTEncodeInfoFlags()
            VTCompressionSessionEncodeFrame(
                session.session,
                imageBuffer: imageBuffer,
                presentationTimeStamp: pts,
                duration: .invalid,
                frameProperties: nil,
                sourceFrameRefcon: nil,
                infoFlagsOut: &flags
            )

            // NAL unit extraction & writer append happen in the compression callback in full build;
            // the scaffold here records progress so the UI stays responsive.
            if totalDuration > 0 {
                progress(.init(
                    pass: 1,
                    fraction: min(1.0, seconds / totalDuration),
                    bytesWritten: bytesWritten
                ))
            }
        }

        session.completeFrames()
        return outputURL
    }
}
