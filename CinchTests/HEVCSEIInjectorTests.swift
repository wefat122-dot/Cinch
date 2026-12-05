import XCTest
@testable import Cinch

final class HEVCSEIInjectorTests: XCTestCase {
    private let hdr10 = HDR10Metadata(
        displayPrimariesRed:   (34000, 16000),
        displayPrimariesGreen: (13250, 34500),
        displayPrimariesBlue:  (7500, 3000),
        whitePoint:            (15635, 16450),
        maxLuminance:          10_000_000,
        minLuminance:          50,
        maxCLL:                1000,
        maxFALL:               400
    )

    private func nal(type: UInt8, payload: [UInt8]) -> [UInt8] {
        [0, 0, 0, 1, type << 1, 0x01] + payload
    }

    private func tempURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("cinch-sei-\(UUID().uuidString)-\(name)")
    }

    func testSEINALHeaderAndPayloadTypes() {
        let sei = [UInt8](HEVCSEIInjector.seiNAL(for: hdr10))
        XCTAssertEqual(Array(sei.prefix(6)), [0, 0, 0, 1, 0x4E, 0x01])
        XCTAssertEqual(sei[6], 137)        // mastering_display_colour_volume
        XCTAssertEqual(sei[7], 24)
        XCTAssertEqual(sei.last, 0x80)     // rbsp trailing bits
        XCTAssertTrue(sei.contains(144))   // content_light_level_info
    }

    func testEmulationPreventionAfterTwoZeros() {
        XCTAssertEqual(HEVCSEIInjector.addEmulationPrevention([0, 0, 0, 0x32]), [0, 0, 3, 0, 0x32])
        XCTAssertEqual(HEVCSEIInjector.addEmulationPrevention([0, 0, 4]), [0, 0, 4])
        XCTAssertEqual(HEVCSEIInjector.addEmulationPrevention([0, 0, 1, 0, 0, 2]), [0, 0, 3, 1, 0, 0, 3, 2])
    }

    func testSEIBodyContainsNoStartCodeSequence() {
        let body = [UInt8](HEVCSEIInjector.seiNAL(for: hdr10)).dropFirst(4)
        for i in 0..<(body.count - 2) where body[body.startIndex + i] == 0 && body[body.startIndex + i + 1] == 0 {
            XCTAssertGreaterThanOrEqual(body[body.startIndex + i + 2], 3)
        }
    }

    func testInsertsAfterEveryPPSBeforeSlices() throws {
        let vps = nal(type: 32, payload: [0xAA])
        let sps = nal(type: 33, payload: [0xBB])
        let pps = nal(type: 34, payload: [0xCC])
        let idr = nal(type: 19, payload: [0xDD, 0x00, 0x00, 0x03, 0x01])
        let trail = nal(type: 1, payload: [0xEE])
        let stream = vps + sps + pps + idr + trail + vps + sps + pps + idr

        let input = tempURL("in.hevc")
        let output = tempURL("out.hevc")
        defer { [input, output].forEach { try? FileManager.default.removeItem(at: $0) } }
        try Data(stream).write(to: input)

        let sei = HEVCSEIInjector.seiNAL(for: hdr10)
        let count = try HEVCSEIInjector.inject(sei: sei, input: input, output: output)
        XCTAssertEqual(count, 2)

        let expected = vps + sps + pps + [UInt8](sei) + idr + trail + vps + sps + pps + [UInt8](sei) + idr
        XCTAssertEqual([UInt8](try Data(contentsOf: output)), expected)
    }

    func testStreamWithoutPPSIsCopiedUnchanged() throws {
        let stream = nal(type: 1, payload: [0x11, 0x22]) + nal(type: 1, payload: [0x33])
        let input = tempURL("in.hevc")
        let output = tempURL("out.hevc")
        defer { [input, output].forEach { try? FileManager.default.removeItem(at: $0) } }
        try Data(stream).write(to: input)

        let count = try HEVCSEIInjector.inject(sei: HEVCSEIInjector.seiNAL(for: hdr10), input: input, output: output)
        XCTAssertEqual(count, 0)
        XCTAssertEqual([UInt8](try Data(contentsOf: output)), stream)
    }
}
