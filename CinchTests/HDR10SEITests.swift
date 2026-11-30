import XCTest
@testable import Cinch

final class HDR10SEITests: XCTestCase {
    private let sample = HDR10Metadata(
        displayPrimariesRed:   (34000, 16000),
        displayPrimariesGreen: (13250, 34500),
        displayPrimariesBlue:  (7500,  3000),
        whitePoint:            (15635, 16450),
        maxLuminance:          10_000_000,
        minLuminance:          50,
        maxCLL:                1000,
        maxFALL:               400
    )

    func testMasteringDisplaySEIIs24Bytes() {
        XCTAssertEqual(sample.masteringDisplaySEI.count, 24)
    }

    func testMasteringDisplaySEIEncodesGreenFirstBigEndian() {
        let data = sample.masteringDisplaySEI
        // bytes 0-1 = green.x = 13250 = 0x33C2
        XCTAssertEqual(data[0], 0x33)
        XCTAssertEqual(data[1], 0xC2)
    }

    func testMasteringDisplaySEIEncodesMaxLuminance() {
        let data = sample.masteringDisplaySEI
        // bytes 16-19 = max luminance = 10,000,000 = 0x00989680
        XCTAssertEqual(data[16], 0x00)
        XCTAssertEqual(data[17], 0x98)
        XCTAssertEqual(data[18], 0x96)
        XCTAssertEqual(data[19], 0x80)
    }

    func testCllSEIIsFourBytes() {
        let cll = try? XCTUnwrap(sample.cllSEI)
        XCTAssertEqual(cll?.count, 4)
    }

    func testCllSEIEncodesBigEndian() throws {
        let cll = try XCTUnwrap(sample.cllSEI)
        // maxCLL 1000 = 0x03E8, maxFALL 400 = 0x0190
        XCTAssertEqual(cll[0], 0x03)
        XCTAssertEqual(cll[1], 0xE8)
        XCTAssertEqual(cll[2], 0x01)
        XCTAssertEqual(cll[3], 0x90)
    }

    func testCllSEIIsNilWhenValuesMissing() {
        let partial = HDR10Metadata(
            displayPrimariesRed:   (0, 0),
            displayPrimariesGreen: (0, 0),
            displayPrimariesBlue:  (0, 0),
            whitePoint:            (0, 0),
            maxLuminance:          1, minLuminance: 0,
            maxCLL: nil, maxFALL: nil
        )
        XCTAssertNil(partial.cllSEI)
    }

    func testMasterDisplayStringFormat() {
        XCTAssertEqual(
            sample.masterDisplayString,
            "G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,50)"
        )
    }
}
