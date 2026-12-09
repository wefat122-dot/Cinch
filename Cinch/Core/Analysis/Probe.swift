import Foundation

/// Probes a media file with ffprobe and parses the JSON into `MediaMetadata`.
enum Probe {
    static func probe(url: URL, ffprobeURL: URL? = nil) async throws -> MediaMetadata {
        let metadata = try await probeStreams(url: url, ffprobeURL: ffprobeURL)
        return await withFrameHDR10Fallback(metadata, url: url, ffprobeURL: ffprobeURL)
    }

    /// Many HDR10 releases only carry mastering display / CLL as per-frame SEI, not in the
    /// container's stream header. Read the first frame when the stream level has nothing.
    private static func withFrameHDR10Fallback(
        _ metadata: MediaMetadata, url: URL, ffprobeURL: URL?
    ) async -> MediaMetadata {
        guard metadata.video.hdr10Metadata == nil, metadata.video.colorTransfer == "smpte2084" else {
            return metadata
        }
        let args = [
            "-v", "error", "-select_streams", "v:0", "-read_intervals", "%+#1",
            "-show_frames", "-show_entries", "frame=side_data_list", "-of", "json", url.path
        ]
        guard let data = try? await FFprobeProcess.run(arguments: args, ffprobeURL: ffprobeURL),
              let hdr10 = parseFirstFrameHDR10(data) else {
            return metadata
        }
        let v = metadata.video
        let video = VideoStream(
            codec: v.codec, width: v.width, height: v.height, frameRate: v.frameRate,
            bitDepth: v.bitDepth, pixelFormat: v.pixelFormat,
            colorPrimaries: v.colorPrimaries, colorTransfer: v.colorTransfer, colorSpace: v.colorSpace,
            hdr10Metadata: hdr10, leadIn: v.leadIn
        )
        return MediaMetadata(
            duration: metadata.duration, fileSize: metadata.fileSize, container: metadata.container,
            video: video, audioTracks: metadata.audioTracks,
            subtitleTracks: metadata.subtitleTracks, chapters: metadata.chapters
        )
    }

    /// `format.start_time` of a file (the earliest stream start), 0 when unknown.
    static func formatStartTime(url: URL, ffprobeURL: URL? = nil) async throws -> TimeInterval {
        let args = ["-v", "error", "-show_entries", "format=start_time", "-of", "csv=p=0", url.path]
        let data = try await FFprobeProcess.run(arguments: args, ffprobeURL: ffprobeURL)
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(text), value.isFinite else { return 0 }
        return max(0, value)
    }

    /// Video start minus file start, never negative; 0 when either is unknown.
    static func leadIn(videoStart: String?, fileStart: String?) -> TimeInterval {
        guard let video = videoStart.flatMap(Double.init), let file = fileStart.flatMap(Double.init),
              video.isFinite, file.isFinite else { return 0 }
        return max(0, video - file)
    }

    static func parseFirstFrameHDR10(_ data: Data) -> HDR10Metadata? {
        struct Output: Decodable {
            struct Frame: Decodable { let side_data_list: [FFprobeSideData]? }
            let frames: [Frame]?
        }
        guard let output = try? JSONDecoder().decode(Output.self, from: data) else { return nil }
        return extractHDR10(from: output.frames?.first?.side_data_list)
    }

    private static func probeStreams(url: URL, ffprobeURL: URL?) async throws -> MediaMetadata {
        let args = [
            "-v", "error",
            "-print_format", "json",
            "-show_streams",
            "-show_format",
            "-show_chapters",
            url.path
        ]
        let quickArgs = ["-probesize", "1048576", "-analyzeduration", "1000000"] + args
        let indexedExtensions = ["mkv", "webm", "mp4", "mov", "m4v"]
        if indexedExtensions.contains(url.pathExtension.lowercased()),
           let data = try? await FFprobeProcess.run(arguments: quickArgs, ffprobeURL: ffprobeURL),
           let metadata = try? parse(data: data),
           metadata.duration > 0,
           metadata.video.width > 0, metadata.video.height > 0,
           metadata.video.frameRate > 0, !metadata.video.pixelFormat.isEmpty,
           metadata.audioTracks.allSatisfy({ !$0.codec.isEmpty && $0.channels > 0 && $0.sampleRate > 0 }),
           metadata.subtitleTracks.allSatisfy({ !$0.codec.isEmpty }),
           ["matroska,webm", "mov,mp4,m4a,3gp,3g2,mj2"].contains(metadata.container) {
            return metadata
        }

        let data = try await FFprobeProcess.run(arguments: args, ffprobeURL: ffprobeURL)
        return try parse(data: data)
    }

    static func parse(data: Data) throws -> MediaMetadata {
        let decoder = JSONDecoder()
        let raw: FFprobeOutput
        do { raw = try decoder.decode(FFprobeOutput.self, from: data) }
        catch { throw TranscodeError.probeFailed("ffprobe JSON decode failed: \(error)") }

        guard let videoRaw = raw.streams.first(where: { $0.codec_type == "video" }) else {
            throw TranscodeError.unsupportedSource("No video stream found.")
        }

        let video = VideoStream(
            codec: videoRaw.codec_name ?? "",
            width: videoRaw.width ?? 0,
            height: videoRaw.height ?? 0,
            frameRate: Self.encodeFrameRate(real: videoRaw.r_frame_rate, average: videoRaw.avg_frame_rate),
            bitDepth: Int(videoRaw.bits_per_raw_sample ?? "") ?? Self.bitDepth(from: videoRaw.pix_fmt),
            pixelFormat: videoRaw.pix_fmt ?? "",
            colorPrimaries: videoRaw.color_primaries,
            colorTransfer: videoRaw.color_transfer,
            colorSpace: videoRaw.color_space,
            hdr10Metadata: Self.extractHDR10(from: videoRaw.side_data_list),
            leadIn: Self.leadIn(videoStart: videoRaw.start_time, fileStart: raw.format.start_time)
        )

        let audioTracks = raw.streams
            .filter { $0.codec_type == "audio" }
            .enumerated()
            .map { pair -> AudioTrack in
                let (slot, s) = pair
                let title = s.tags?["title"] ?? s.tags?["TITLE"]
                return AudioTrack(
                    index: slot,
                    codec: s.codec_name ?? "",
                    channels: s.channels ?? 0,
                    channelLayout: s.channel_layout ?? "",
                    sampleRate: Int(s.sample_rate ?? "") ?? 0,
                    bitrate: Self.streamBitrate(s),
                    language: s.tags?["language"] ?? s.tags?["LANGUAGE"],
                    title: title,
                    isDefault: s.disposition?.default == 1,
                    isCommentary: Self.detectCommentary(title: title),
                    isAtmos: Self.detectAtmos(codec: s.codec_name, title: title, profile: s.profile),
                    profile: s.profile
                )
            }

        let subtitleTracks = raw.streams
            .filter { $0.codec_type == "subtitle" }
            .enumerated()
            .map { pair -> SubtitleTrack in
                let (slot, s) = pair
                let codec = s.codec_name ?? ""
                return SubtitleTrack(
                    index: slot,
                    codec: codec,
                    language: s.tags?["language"] ?? s.tags?["LANGUAGE"],
                    title: s.tags?["title"] ?? s.tags?["TITLE"],
                    isDefault: s.disposition?.default == 1,
                    isForced: s.disposition?.forced == 1,
                    isGraphical: Self.isGraphicalSubtitle(codec)
                )
            }

        let chapters = raw.chapters?.map { c in
            Chapter(
                start: Double(c.start_time ?? "") ?? 0,
                end: Double(c.end_time ?? "") ?? 0,
                title: c.tags?["title"]
            )
        } ?? []

        let duration = Double(raw.format.duration ?? "") ?? 0
        let fileSize = Int64(raw.format.size ?? "") ?? 0

        return MediaMetadata(
            duration: duration,
            fileSize: fileSize,
            container: raw.format.format_name ?? "",
            video: video,
            audioTracks: audioTracks,
            subtitleTracks: subtitleTracks,
            chapters: chapters
        )
    }

    // MARK: - helpers

    static func parseFrameRate(_ fraction: String?) -> Double {
        guard let f = fraction else { return 0 }
        let parts = f.split(separator: "/")
        if parts.count == 2, let n = Double(parts[0]), let d = Double(parts[1]), d != 0 {
            return n / d
        }
        return Double(f) ?? 0
    }

    /// The constant rate the encoders resample to and the muxer stamps on the raw
    /// stream. `r_frame_rate` is the stream's base rate and is exact for CFR sources;
    /// for VFR sources it's often a multiple (e.g. 120 for a ~30 fps phone clip), so
    /// fall back to the average rate when the two disagree.
    static func encodeFrameRate(real: String?, average: String?) -> Double {
        let r = parseFrameRate(real)
        let avg = parseFrameRate(average)
        guard avg > 0, avg.isFinite else { return r }
        guard r > 0, r.isFinite else { return avg }
        return abs(r - avg) / avg > 0.01 ? avg : r
    }

    /// ffprobe leaves `bit_rate` empty for most Matroska audio; mkvmerge writes the
    /// real figure into the `BPS` statistics tag.
    private static func streamBitrate(_ s: FFprobeStream) -> Int? {
        if let value = Int(s.bit_rate ?? ""), value > 0 { return value }
        for key in ["BPS", "BPS-eng", "bps"] {
            if let value = Int(s.tags?[key] ?? ""), value > 0 { return value }
        }
        return nil
    }

    static func bitDepth(from pixFmt: String?) -> Int {
        guard let p = pixFmt else { return 8 }
        if p.contains("10") { return 10 }
        if p.contains("12") { return 12 }
        return 8
    }

    static func detectCommentary(title: String?) -> Bool {
        guard let t = title?.lowercased() else { return false }
        return t.contains("commentary") || t.contains("director") || t.contains("评论") || t.contains("commentar")
    }

    static func detectAtmos(codec: String?, title: String?, profile: String?) -> Bool {
        if profile?.lowercased().contains("atmos") == true { return true }
        if title?.lowercased().contains("atmos") == true { return true }
        return (codec == "truehd" || codec == "eac3") && (title?.lowercased().contains("7.1") == true)
    }

    static func isGraphicalSubtitle(_ codec: String) -> Bool {
        ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "dvbsub", "pgssub"].contains(codec)
    }

    static func extractHDR10(from sideData: [FFprobeSideData]?) -> HDR10Metadata? {
        guard let sideData else { return nil }
        let mastering = sideData.first { $0.side_data_type?.lowercased().contains("mastering") == true }
        guard let m = mastering,
              let rx = parseFraction(m.red_x), let ry = parseFraction(m.red_y),
              let gx = parseFraction(m.green_x), let gy = parseFraction(m.green_y),
              let bx = parseFraction(m.blue_x), let by = parseFraction(m.blue_y),
              let wx = parseFraction(m.white_point_x), let wy = parseFraction(m.white_point_y),
              let maxL = parseFraction(m.max_luminance),
              let minL = parseFraction(m.min_luminance)
        else { return nil }

        let cll = sideData.first { $0.side_data_type?.lowercased().contains("content light") == true }

        return HDR10Metadata(
            displayPrimariesRed: (rx, ry),
            displayPrimariesGreen: (gx, gy),
            displayPrimariesBlue: (bx, by),
            whitePoint: (wx, wy),
            maxLuminance: maxL,
            minLuminance: minL,
            maxCLL: cll?.max_content,
            maxFALL: cll?.max_average
        )
    }

    /// ffprobe reports mastering metadata as "num/den" scaled fractions; return the "num".
    static func parseFraction(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        if let num = Int(raw) { return num }
        let parts = raw.split(separator: "/")
        if parts.count == 2, let num = Int(parts[0]) { return num }
        return nil
    }
}

// MARK: - ffprobe JSON schema (subset used)

private struct FFprobeOutput: Decodable {
    let streams: [FFprobeStream]
    let format: FFprobeFormat
    let chapters: [FFprobeChapter]?
}

private struct FFprobeStream: Decodable {
    let index: Int
    let codec_type: String?
    let codec_name: String?
    let profile: String?

    let width: Int?
    let height: Int?
    let r_frame_rate: String?
    let avg_frame_rate: String?
    let bits_per_raw_sample: String?
    let pix_fmt: String?
    let color_primaries: String?
    let color_transfer: String?
    let color_space: String?
    let start_time: String?

    let channels: Int?
    let channel_layout: String?
    let sample_rate: String?
    let bit_rate: String?

    let tags: [String: String]?
    let disposition: FFprobeDisposition?
    let side_data_list: [FFprobeSideData]?
}

private struct FFprobeDisposition: Decodable {
    let `default`: Int?
    let forced: Int?
    let comment: Int?
}

struct FFprobeSideData: Decodable {
    let side_data_type: String?

    // Mastering display
    let red_x: String?
    let red_y: String?
    let green_x: String?
    let green_y: String?
    let blue_x: String?
    let blue_y: String?
    let white_point_x: String?
    let white_point_y: String?
    let max_luminance: String?
    let min_luminance: String?

    // Content light level
    let max_content: Int?
    let max_average: Int?
}

private struct FFprobeFormat: Decodable {
    let duration: String?
    let start_time: String?
    let size: String?
    let format_name: String?
    let bit_rate: String?
    let tags: [String: String]?
}

private struct FFprobeChapter: Decodable {
    let start_time: String?
    let end_time: String?
    let tags: [String: String]?
}
