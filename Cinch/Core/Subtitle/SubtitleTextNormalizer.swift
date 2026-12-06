import Foundation

/// ffmpeg's subtitle decoders and libass expect UTF-8. Chinese .srt/.ass files are
/// very often GBK / GB18030 (or Big5, or UTF-16 from Windows tools); muxing those
/// fails with "Invalid UTF-8 in decoded subtitles text".
///
/// `utf8Copy(of:)` returns `nil` when the file is already UTF-8, otherwise writes a
/// UTF-8 copy into Caches/Cinch/subs that the caller deletes when the job ends.
enum SubtitleTextNormalizer {
    enum NormalizeError: Error, Equatable {
        case unreadable
        case unknownEncoding
    }

    static func utf8Copy(of url: URL) throws -> URL? {
        guard let data = try? Data(contentsOf: url) else { throw NormalizeError.unreadable }
        guard let text = try decodeIfNeeded(data) else { return nil }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cinch/subs", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = url.pathExtension.isEmpty ? "srt" : url.pathExtension
        let copy = dir.appendingPathComponent("\(UUID().uuidString).\(ext)")
        try Data(text.utf8).write(to: copy)
        return copy
    }

    /// `nil` when `data` is already plain UTF-8 (with or without BOM).
    static func decodeIfNeeded(_ data: Data) throws -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let text = String(data: data, encoding: .utf16) else {
                throw NormalizeError.unknownEncoding
            }
            return text
        }
        if String(data: data, encoding: .utf8) != nil { return nil }

        for encoding in fallbackEncodings {
            if let text = String(data: data, encoding: encoding) { return text }
        }
        throw NormalizeError.unknownEncoding
    }

    /// GB18030 first (superset of GBK/GB2312, the common case), then Big5.
    private static let fallbackEncodings: [String.Encoding] = [
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue),
        CFStringEncoding(CFStringEncodings.big5_HKSCS_1999.rawValue),
    ].map { String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding($0)) }
}
