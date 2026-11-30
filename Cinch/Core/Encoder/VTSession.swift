import Foundation
import VideoToolbox
import CoreMedia

/// Thin wrapper around `VTCompressionSession` with HEVC Main10 + HDR10 configuration.
///
/// Not `Sendable`; the owning encoder is responsible for isolating access.
final class VTSession {
    let session: VTCompressionSession

    init(width: Int, height: Int) throws {
        var session: VTCompressionSession?
        let spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true
        ]
        let status = VTCompressionSessionCreate(
            allocator: nil,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: spec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard status == noErr, let created = session else {
            throw TranscodeError.vtInitFailed
        }
        self.session = created
    }

    deinit {
        VTCompressionSessionInvalidate(session)
    }

    // MARK: - Configuration

    func configureHEVCMain10() {
        setProperty(kVTCompressionPropertyKey_ProfileLevel,
                    value: kVTProfileLevel_HEVC_Main10_AutoLevel)
        setProperty(kVTCompressionPropertyKey_RealTime, value: kCFBooleanFalse)
    }

    func configureHDR10(_ metadata: HDR10Metadata) {
        setProperty(kVTCompressionPropertyKey_ColorPrimaries,
                    value: kCMFormatDescriptionColorPrimaries_ITU_R_2020)
        setProperty(kVTCompressionPropertyKey_TransferFunction,
                    value: kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ)
        setProperty(kVTCompressionPropertyKey_YCbCrMatrix,
                    value: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020)

        setProperty(kVTCompressionPropertyKey_MasteringDisplayColorVolume,
                    value: metadata.masteringDisplaySEI as CFData)
        if let cll = metadata.cllSEI {
            setProperty(kVTCompressionPropertyKey_ContentLightLevelInfo, value: cll as CFData)
        }

        setProperty(kVTCompressionPropertyKey_HDRMetadataInsertionMode,
                    value: kVTHDRMetadataInsertionMode_Auto)
    }

    func configureBitrate(avg: Int, vbvMaxrate: Int) {
        setProperty(kVTCompressionPropertyKey_AverageBitRate, value: avg as CFNumber)
        // DataRateLimits = [bytes, seconds]
        let bytesPerSecond = vbvMaxrate / 8
        setProperty(kVTCompressionPropertyKey_DataRateLimits,
                    value: [bytesPerSecond, 1] as CFArray)
    }

    func configureGOP(frameRate: Double) {
        let gop = max(Int(frameRate * 2), 24)
        setProperty(kVTCompressionPropertyKey_MaxKeyFrameInterval, value: gop as CFNumber)
    }

    func setBitrate(_ bps: Int) {
        setProperty(kVTCompressionPropertyKey_AverageBitRate, value: bps as CFNumber)
    }

    func prepareToEncode() {
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    func completeFrames() {
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    }

    // MARK: - Internal

    private func setProperty(_ key: CFString, value: AnyObject) {
        VTSessionSetProperty(session, key: key, value: value)
    }
}
