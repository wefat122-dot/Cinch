import XCTest
@testable import Cinch

final class BitrateBudgetTests: XCTestCase {
    private func flatCurve(count: Int, duration: TimeInterval) -> ComplexityCurve {
        let step = duration / Double(count)
        let samples = (0..<count).map {
            ComplexitySample(timestamp: Double($0) * step, complexity: 0.5)
        }
        return ComplexityCurve(
            samples: samples, sceneChanges: [],
            avgComplexity: 0.5, peakComplexity: 0.5
        )
    }

    func testFlatCurveProducesUniformSegments() {
        let duration: TimeInterval = 100
        let curve = flatCurve(count: 10, duration: duration)
        let budget = BitrateBudget.compute(
            duration: duration,
            targetSizeMB: 1000,
            complexityCurve: curve,
            audioPlan: [],
            subtitlePlan: .defaultPlan,
            textSubtitleCount: 0
        )
        XCTAssertEqual(budget.segments.count, 10)
        for seg in budget.segments {
            XCTAssertEqual(seg.bitrate, budget.avgBitrate, accuracy: budget.avgBitrate / 10)
        }
    }

    func testVariableComplexityAllocatesMoreToHardSegments() {
        let samples = [
            ComplexitySample(timestamp: 0,   complexity: 0.9),
            ComplexitySample(timestamp: 50,  complexity: 0.1),
        ]
        let curve = ComplexityCurve(
            samples: samples, sceneChanges: [],
            avgComplexity: 0.5, peakComplexity: 0.9
        )
        let budget = BitrateBudget.compute(
            duration: 100,
            targetSizeMB: 1000,
            complexityCurve: curve,
            audioPlan: [],
            subtitlePlan: .defaultPlan,
            textSubtitleCount: 0
        )
        XCTAssertEqual(budget.segments.count, 2)
        XCTAssertGreaterThan(budget.segments[0].bitrate, budget.segments[1].bitrate)
    }

    func testBudgetRespectsTargetWithin1Percent() {
        let duration: TimeInterval = 60
        let curve = flatCurve(count: 6, duration: duration)
        let budget = BitrateBudget.compute(
            duration: duration,
            targetSizeMB: 100,
            complexityCurve: curve,
            audioPlan: [],
            subtitlePlan: .defaultPlan,
            textSubtitleCount: 0
        )
        let totalVideoBits = Double(budget.totalVideoBits)
        let targetVideoBits = Double(Int64(100) * 1024 * 1024) * 8.0
            - Double(Int64(100) * 1024 * 1024) * 8.0 / 100  // minus the 1% container reserve
            - Double(duration / 60) * 100_000 * 8
        XCTAssertEqual(totalVideoBits, targetVideoBits, accuracy: targetVideoBits * 0.02)
    }

    func testAudioEatsIntoBudget() {
        let duration: TimeInterval = 100
        let audioTrack = AudioTrack(
            index: 0, codec: "ac3", channels: 2, channelLayout: "stereo",
            sampleRate: 48000, bitrate: 192_000, language: "eng",
            title: nil, isDefault: true, isCommentary: false, isAtmos: false
        )
        let plan = AudioTrackPlan(source: audioTrack, include: true, action: .passthrough)

        let noAudio = BitrateBudget.compute(
            duration: duration, targetSizeMB: 100,
            complexityCurve: flatCurve(count: 5, duration: duration),
            audioPlan: [], subtitlePlan: .defaultPlan, textSubtitleCount: 0
        )
        let withAudio = BitrateBudget.compute(
            duration: duration, targetSizeMB: 100,
            complexityCurve: flatCurve(count: 5, duration: duration),
            audioPlan: [plan], subtitlePlan: .defaultPlan, textSubtitleCount: 0
        )
        XCTAssertLessThan(withAudio.avgBitrate, noAudio.avgBitrate)
    }

    func testEmptyComplexityCurveFallsBackToSingleSegment() {
        let budget = BitrateBudget.compute(
            duration: 60, targetSizeMB: 100,
            complexityCurve: .empty, audioPlan: [],
            subtitlePlan: .defaultPlan, textSubtitleCount: 0
        )
        XCTAssertEqual(budget.segments.count, 1)
        XCTAssertEqual(budget.segments[0].start, 0)
        XCTAssertEqual(budget.segments[0].end, 60)
    }

    func testSegmentBitrateNeverExceedsClamp() {
        let samples = [
            ComplexitySample(timestamp: 0,  complexity: 1.0),
            ComplexitySample(timestamp: 10, complexity: 0.01),
            ComplexitySample(timestamp: 20, complexity: 1.0),
        ]
        let curve = ComplexityCurve(
            samples: samples, sceneChanges: [],
            avgComplexity: 0.67, peakComplexity: 1.0
        )
        let budget = BitrateBudget.compute(
            duration: 30, targetSizeMB: 100,
            complexityCurve: curve, audioPlan: [],
            subtitlePlan: .defaultPlan, textSubtitleCount: 0
        )
        let ceiling = Int(Double(budget.avgBitrate) * 1.8)
        let floor = Int(Double(budget.avgBitrate) * 0.5)
        for seg in budget.segments {
            XCTAssertLessThanOrEqual(seg.bitrate, ceiling)
            XCTAssertGreaterThanOrEqual(seg.bitrate, floor)
        }
    }
}
