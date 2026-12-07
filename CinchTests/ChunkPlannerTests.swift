import XCTest
@testable import Cinch

final class ChunkPlannerTests: XCTestCase {
    func testNoCutsSplitsAtMax() {
        let c = ChunkPlanner.chunks(totalFrames: 3600, frameRate: 24, sceneChanges: [])   // 150 s
        XCTAssertEqual(c.map(\.startFrame), [0, 1440, 2880])
        XCTAssertEqual(c.map(\.frameCount), [1440, 1440, 720])
        XCTAssertEqual(c.map(\.isLast), [false, false, true])
    }

    func testCutsPreferred() {
        let c = ChunkPlanner.chunks(totalFrames: 3600, frameRate: 24, sceneChanges: [5, 25, 50, 70])
        XCTAssertEqual(c.map(\.startFrame), [0, 600, 1200, 1680, 3120])   // 1680→3120: no cut within 20–60 s
    }

    func testShortVideoIsOneChunk() {
        let c = ChunkPlanner.chunks(totalFrames: 530, frameRate: 24, sceneChanges: [10])
        XCTAssertEqual(c, [EncodeChunk(startFrame: 0, frameCount: 530, isLast: true)])
    }

    func testTinyRemainderMerged() {
        let c = ChunkPlanner.chunks(totalFrames: 1440 + 200, frameRate: 24, sceneChanges: [])
        XCTAssertEqual(c, [EncodeChunk(startFrame: 0, frameCount: 1640, isLast: true)])
    }

    /// Under 1/60 fps a chunk can't hold a frame (maxFrames 0); this used to loop forever.
    func testFrameRateTooLowForAChunkIsOneChunk() {
        XCTAssertEqual(ChunkPlanner.chunks(totalFrames: 10, frameRate: 0.001, sceneChanges: [2000, 5000]),
                       [EncodeChunk(startFrame: 0, frameCount: 10, isLast: true)])
        XCTAssertEqual(ChunkPlanner.chunks(totalFrames: 1, frameRate: 0.01, sceneChanges: []),
                       [EncodeChunk(startFrame: 0, frameCount: 1, isLast: true)])
    }

    func testOneFrameVideoIsOneChunk() {
        XCTAssertEqual(ChunkPlanner.chunks(totalFrames: 1, frameRate: 24, sceneChanges: []),
                       [EncodeChunk(startFrame: 0, frameCount: 1, isLast: true)])
    }

    /// A 4 s window rounds to 0 frames under 0.125 fps; every window must still hold a frame.
    func testProbeWindowsAtVeryLowFrameRateHoldAFrame() {
        for (frames, rate) in [(10, 0.001), (10, 0.1), (3, 0.1), (100, 0.01)] {
            let w = ProbeSampler.windows(totalFrames: frames, frameRate: rate)
            XCTAssertFalse(w.isEmpty, "\(frames) @ \(rate)")
            for window in w {
                XCTAssertGreaterThanOrEqual(window.frameCount, 1, "\(frames) @ \(rate)")
                XCTAssertGreaterThanOrEqual(window.startFrame, 0, "\(frames) @ \(rate)")
                XCTAssertLessThanOrEqual(window.startFrame + window.frameCount, frames, "\(frames) @ \(rate)")
            }
        }
    }

    func testProbeWindowsShortClipIsWhole() {
        XCTAssertEqual(ProbeSampler.windows(totalFrames: 530, frameRate: 24),
                       [EncodeChunk(startFrame: 0, frameCount: 530, isLast: false)])
    }

    func testProbeWindowsTwoHourFilm() {
        let w = ProbeSampler.windows(totalFrames: 172_800, frameRate: 24)
        XCTAssertEqual(w.count, 40)
        XCTAssertTrue(w.allSatisfy { $0.frameCount == 96 })
        XCTAssertEqual(w.first?.startFrame, 2112)   // center 2160 − 48
    }

    func testProbeWindowsFiveMinutesHasThree() {
        XCTAssertEqual(ProbeSampler.windows(totalFrames: 7200, frameRate: 24).count, 3)
    }

    func testChunkComplexityAveragesSamplesInside() {
        let curve = ComplexityCurve(
            samples: [0.0, 1.0, 2.0, 3.0].enumerated().map {
                ComplexitySample(timestamp: $0.element, complexity: 0.2 + 0.2 * Double($0.offset))
            },
            sceneChanges: [], avgComplexity: 0.5, peakComplexity: 0.8)
        let chunk = EncodeChunk(startFrame: 24, frameCount: 48, isLast: false)   // 1 s ..< 3 s
        XCTAssertEqual(ChunkPlanner.complexity(of: chunk, frameRate: 24, curve: curve), 0.5, accuracy: 1e-9)
    }

    func testChunkComplexityFallbacks() {
        let chunk = EncodeChunk(startFrame: 1000, frameCount: 48, isLast: false)
        XCTAssertEqual(ChunkPlanner.complexity(of: chunk, frameRate: 24, curve: .empty), 1)
        let curve = ComplexityCurve(samples: [ComplexitySample(timestamp: 0, complexity: 0.3)],
                                    sceneChanges: [], avgComplexity: 0.42, peakComplexity: 0.3)
        XCTAssertEqual(ChunkPlanner.complexity(of: chunk, frameRate: 24, curve: curve), 0.42, accuracy: 1e-9)
    }
}
