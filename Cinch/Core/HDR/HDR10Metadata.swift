import Foundation

/// HDR10 static metadata parsed from ffprobe `side_data_list`.
///
/// Values stored in the "scaled" integer form used by HEVC SEI messages:
/// - display primaries and white point: chromaticity × 50000
/// - luminance: cd/m² × 10000
/// - max CLL / max FALL: cd/m² (unscaled)
struct HDR10Metadata: Hashable, Sendable {
    // Mastering Display Color Volume (SMPTE ST 2086)
    let displayPrimariesRed: (x: Int, y: Int)
    let displayPrimariesGreen: (x: Int, y: Int)
    let displayPrimariesBlue: (x: Int, y: Int)
    let whitePoint: (x: Int, y: Int)
    let maxLuminance: Int   // cd/m² × 10000
    let minLuminance: Int   // cd/m² × 10000

    // Content Light Level
    let maxCLL: Int?
    let maxFALL: Int?

    static func == (lhs: HDR10Metadata, rhs: HDR10Metadata) -> Bool {
        lhs.displayPrimariesRed == rhs.displayPrimariesRed
            && lhs.displayPrimariesGreen == rhs.displayPrimariesGreen
            && lhs.displayPrimariesBlue == rhs.displayPrimariesBlue
            && lhs.whitePoint == rhs.whitePoint
            && lhs.maxLuminance == rhs.maxLuminance
            && lhs.minLuminance == rhs.minLuminance
            && lhs.maxCLL == rhs.maxCLL
            && lhs.maxFALL == rhs.maxFALL
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(displayPrimariesRed.x); hasher.combine(displayPrimariesRed.y)
        hasher.combine(displayPrimariesGreen.x); hasher.combine(displayPrimariesGreen.y)
        hasher.combine(displayPrimariesBlue.x); hasher.combine(displayPrimariesBlue.y)
        hasher.combine(whitePoint.x); hasher.combine(whitePoint.y)
        hasher.combine(maxLuminance); hasher.combine(minLuminance)
        hasher.combine(maxCLL); hasher.combine(maxFALL)
    }

    /// x265 `master-display=G(gx,gy)B(bx,by)R(rx,ry)WP(wx,wy)L(maxL,minL)` string.
    var masterDisplayString: String {
        let g = "G(\(displayPrimariesGreen.x),\(displayPrimariesGreen.y))"
        let b = "B(\(displayPrimariesBlue.x),\(displayPrimariesBlue.y))"
        let r = "R(\(displayPrimariesRed.x),\(displayPrimariesRed.y))"
        let wp = "WP(\(whitePoint.x),\(whitePoint.y))"
        let l = "L(\(maxLuminance),\(minLuminance))"
        return g + b + r + wp + l
    }

    /// x265 `max-cll=<max>,<avg>` string, or nil when CLL data is missing.
    var maxCllString: String? {
        guard let cll = maxCLL, let fall = maxFALL else { return nil }
        return "\(cll),\(fall)"
    }

    /// 24-byte MDCV SEI payload (big-endian), ready for `kVTCompressionPropertyKey_MasteringDisplayColorVolume`.
    var masteringDisplaySEI: Data {
        var data = Data(capacity: 24)
        for value in [
            displayPrimariesGreen.x, displayPrimariesGreen.y,
            displayPrimariesBlue.x,  displayPrimariesBlue.y,
            displayPrimariesRed.x,   displayPrimariesRed.y,
            whitePoint.x,            whitePoint.y
        ] {
            let u = UInt16(clamping: value).bigEndian
            withUnsafeBytes(of: u) { data.append(contentsOf: $0) }
        }
        for value in [maxLuminance, minLuminance] {
            let u = UInt32(clamping: value).bigEndian
            withUnsafeBytes(of: u) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// 4-byte CLL SEI payload (big-endian), nil when CLL is unknown.
    var cllSEI: Data? {
        guard let cll = maxCLL, let fall = maxFALL else { return nil }
        var data = Data(capacity: 4)
        let maxCllBE = UInt16(clamping: cll).bigEndian
        let maxFallBE = UInt16(clamping: fall).bigEndian
        withUnsafeBytes(of: maxCllBE)  { data.append(contentsOf: $0) }
        withUnsafeBytes(of: maxFallBE) { data.append(contentsOf: $0) }
        return data
    }
}
