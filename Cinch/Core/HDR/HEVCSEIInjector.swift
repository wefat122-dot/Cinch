import Foundation

/// Inserts HDR10 static-metadata SEI into an Annex B HEVC elementary stream.
///
/// ffmpeg's `hevc_videotoolbox` encoder drops mastering-display and content-light-level
/// side data, so the fast tier writes them back: one prefix SEI NAL (type 39) after every
/// PPS, i.e. at the head of each keyframe access unit, before its first slice.
enum HEVCSEIInjector {
    private static let ppsType: UInt8 = 34
    private static let chunkSize = 8 * 1024 * 1024

    /// Complete prefix SEI NAL unit including a 4-byte start code.
    static func seiNAL(for metadata: HDR10Metadata) -> Data {
        var rbsp: [UInt8] = []
        appendMessage(type: 137, payload: metadata.masteringDisplaySEI, to: &rbsp)
        if let cll = metadata.cllSEI {
            appendMessage(type: 144, payload: cll, to: &rbsp)
        }
        rbsp.append(0x80) // rbsp_trailing_bits

        var nal: [UInt8] = [0x00, 0x00, 0x00, 0x01, 0x4E, 0x01] // type 39, layer 0, tid 1
        nal.append(contentsOf: addEmulationPrevention(rbsp))
        return Data(nal)
    }

    /// Copies `input` to `output`, inserting `sei` after every PPS NAL unit.
    /// Returns how many SEI units were inserted.
    @discardableResult
    static func inject(sei: Data, input: URL, output: URL) throws -> Int {
        guard let reader = InputStream(url: input) else { throw CocoaError(.fileReadNoSuchFile) }
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }
        reader.open()
        defer { reader.close() }

        let seiBytes = [UInt8](sei)
        var inbuf = [UInt8](repeating: 0, count: chunkSize)
        var out: [UInt8] = []
        out.reserveCapacity(chunkSize + seiBytes.count * 4)

        var pendingZeros = 0
        var expectingHeader = false
        var insidePPS = false
        var inserted = 0

        while true {
            let count = reader.read(&inbuf, maxLength: chunkSize)
            if count < 0 { throw reader.streamError ?? CocoaError(.fileReadUnknown) }
            if count == 0 { break }
            try Task.checkCancellation()

            for i in 0..<count {
                let byte = inbuf[i]
                if byte == 0 {
                    pendingZeros += 1
                    continue
                }
                if byte == 1 && pendingZeros >= 2 {
                    if insidePPS {
                        out.append(contentsOf: seiBytes)
                        inserted += 1
                        insidePPS = false
                    }
                    out.append(contentsOf: repeatElement(0, count: pendingZeros))
                    out.append(1)
                    pendingZeros = 0
                    expectingHeader = true
                    continue
                }
                if pendingZeros > 0 {
                    out.append(contentsOf: repeatElement(0, count: pendingZeros))
                    pendingZeros = 0
                }
                if expectingHeader {
                    insidePPS = (byte >> 1) & 0x3F == ppsType
                    expectingHeader = false
                }
                out.append(byte)
            }

            if out.count >= chunkSize {
                writer.write(Data(out))
                out.removeAll(keepingCapacity: true)
            }
        }

        out.append(contentsOf: repeatElement(0, count: pendingZeros))
        writer.write(Data(out))
        return inserted
    }

    private static func appendMessage(type: Int, payload: Data, to rbsp: inout [UInt8]) {
        appendSEIValue(type, to: &rbsp)
        appendSEIValue(payload.count, to: &rbsp)
        rbsp.append(contentsOf: payload)
    }

    /// SEI payload type/size coding: runs of 0xFF followed by the remainder.
    private static func appendSEIValue(_ value: Int, to rbsp: inout [UInt8]) {
        var remaining = value
        while remaining >= 255 {
            rbsp.append(0xFF)
            remaining -= 255
        }
        rbsp.append(UInt8(remaining))
    }

    static func addEmulationPrevention(_ rbsp: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(rbsp.count + rbsp.count / 16)
        var zeros = 0
        for byte in rbsp {
            if zeros >= 2 && byte <= 3 {
                result.append(0x03)
                zeros = 0
            }
            result.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
        return result
    }
}
