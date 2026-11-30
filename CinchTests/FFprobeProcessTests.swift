import Foundation
import XCTest
@testable import Cinch

@MainActor
final class FFprobeProcessTests: XCTestCase {
    func testDrainsLargeOutputAndDiagnosticsBeforeExit() async throws {
        let output = try await FFprobeProcess.run(
            arguments: ["-c", "/bin/dd if=/dev/zero bs=65536 count=16 >&2 2>/dev/null; /bin/dd if=/dev/zero bs=65536 count=16 2>/dev/null"],
            ffprobeURL: URL(fileURLWithPath: "/bin/sh")
        )
        XCTAssertEqual(output.count, 1_048_576)
    }
}
