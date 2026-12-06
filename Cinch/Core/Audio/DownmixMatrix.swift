import Foundation

/// ffmpeg audio filters for the two downmix actions.
///
/// The rematrix is left to libswresample, which knows every source layout
/// (5.1, 5.1(side), 6.1, 7.1 …). For 7.1 it folds the back pair into the side pair
/// *before* matrix-encoding, so content present in both BL and SL adds up instead
/// of cancelling (the old hand-written `pan` subtracted SL from BL).
///
/// Levels: dialogue keeps the usual −3 dB centre gain, LFE is mixed in at −6 dB,
/// and a transparent limiter catches the peaks where several full-scale channels
/// sum above 0 dBFS. Normalising the matrix instead would make dialogue ~12 dB
/// quieter than the source.
enum DownmixMatrix {
    static let limiter = "alimiter=limit=0.97:level=disabled:latency=1"

    /// Dolby Pro Logic II matrix-encoded stereo.
    static let proLogicIIFilter =
        "aresample=ochl=stereo:matrix_encoding=dplii:lfe_mix_level=0.5,\(limiter)"

    /// Discrete 5.1 for AC-3 (7.1 folds back channels into the sides).
    static let surround51Filter = "aresample=ochl=5.1(side),\(limiter)"
}
