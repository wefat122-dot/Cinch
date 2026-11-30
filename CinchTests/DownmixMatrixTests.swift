import XCTest
@testable import Cinch

final class DownmixMatrixTests: XCTestCase {
    func testProLogicIIFilterContainsPanStereoAndTwoChannels() {
        let filter = DownmixMatrix.proLogicIIFilter
        XCTAssertTrue(filter.hasPrefix("pan=stereo|"))
        XCTAssertTrue(filter.contains("c0="))
        XCTAssertTrue(filter.contains("c1="))
    }

    func testLeftChannelMixesFCFLBL() {
        let filter = DownmixMatrix.proLogicIIFilter
        XCTAssertTrue(filter.contains("c0=0.707*FC+1.0*FL+0.707*BL"))
    }

    func testRightChannelIsMirror() {
        let filter = DownmixMatrix.proLogicIIFilter
        XCTAssertTrue(filter.contains("c1=0.707*FC+1.0*FR+0.707*BR"))
    }

    func testCoefficientsLeftRightAreMirrored() {
        let (left, right) = DownmixMatrix.proLogicIICoefficients
        XCTAssertEqual(left["FL"], right["FR"])
        XCTAssertEqual(left["BL"], right["BR"])
        XCTAssertEqual(left["BR"], right["BL"])
        XCTAssertEqual(left["SL"], right["SR"])
        XCTAssertEqual(left["FC"], right["FC"])
    }
}
