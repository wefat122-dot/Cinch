import Foundation

/// Dolby Pro Logic II downmix coefficients packed as an ffmpeg `pan` filter string.
///
/// Source layout → stereo:
///   L  =  0.707·FC + 1.0·FL + 0.707·BL - 0.707·BR - 0.707·SL + 0.707·SR
///   R  =  0.707·FC + 1.0·FR + 0.707·BR - 0.707·BL - 0.707·SR + 0.707·SL
///
/// Use this directly after `-af`:
///
///     -af "\(DownmixMatrix.proLogicIIFilter)"
enum DownmixMatrix {
    static let proLogicIIFilter: String = {
        let c0 = "c0=0.707*FC+1.0*FL+0.707*BL-0.707*BR-0.707*SL+0.707*SR"
        let c1 = "c1=0.707*FC+1.0*FR+0.707*BR-0.707*BL-0.707*SR+0.707*SL"
        return "pan=stereo|\(c0)|\(c1)"
    }()

    /// Coefficients applied to each input channel when producing the left/right output.
    static let proLogicIICoefficients: (left: [String: Double], right: [String: Double]) = (
        left: [
            "FC": 0.707,
            "FL": 1.0,
            "BL": 0.707,
            "BR": -0.707,
            "SL": -0.707,
            "SR": 0.707
        ],
        right: [
            "FC": 0.707,
            "FR": 1.0,
            "BR": 0.707,
            "BL": -0.707,
            "SR": -0.707,
            "SL": 0.707
        ]
    )
}
