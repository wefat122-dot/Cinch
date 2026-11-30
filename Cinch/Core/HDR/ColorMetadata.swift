import Foundation

/// Color space info used downstream when configuring the encoder.
struct ColorMetadata: Hashable, Sendable {
    let primaries: String?
    let transfer: String?
    let matrix: String?

    var isBT2020: Bool {
        primaries?.contains("2020") == true || matrix?.contains("2020") == true
    }

    var isPQ: Bool { transfer == "smpte2084" }
    var isHLG: Bool { transfer == "arib-std-b67" }
}
