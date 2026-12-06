import XCTest
@testable import Cinch

final class DownmixMatrixTests: XCTestCase {
    func testStereoUsesSwresampleDPLIIWithLFEAndLimiter() {
        let filter = DownmixMatrix.proLogicIIFilter
        XCTAssertTrue(filter.hasPrefix("aresample=ochl=stereo:matrix_encoding=dplii"))
        XCTAssertTrue(filter.contains("lfe_mix_level=0.5"))
        XCTAssertTrue(filter.hasSuffix(DownmixMatrix.limiter))
        XCTAssertFalse(filter.contains("pan="), "hand-written pan cancelled 7.1 surrounds")
    }

    func testSurroundTargets51Side() {
        XCTAssertTrue(DownmixMatrix.surround51Filter.hasPrefix("aresample=ochl=5.1(side)"))
    }
}
