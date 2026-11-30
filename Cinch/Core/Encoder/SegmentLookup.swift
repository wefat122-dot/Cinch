import Foundation

/// Tracks the "current segment" as encoded frame timestamps advance.
///
/// Tiny stateful helper, pulled out of HardwareEncoder so it can be unit-tested.
struct SegmentLookup {
    let segments: [BitrateSegment]
    private(set) var currentIndex: Int

    init(segments: [BitrateSegment]) {
        self.segments = segments
        self.currentIndex = 0
    }

    /// Advance until the segment containing `pts` is current.
    /// Returns the new segment when we crossed into it, or nil when still inside the previous segment.
    mutating func advance(to pts: TimeInterval) -> BitrateSegment? {
        guard !segments.isEmpty else { return nil }
        var advanced = false
        while currentIndex < segments.count - 1 && pts >= segments[currentIndex].end {
            currentIndex += 1
            advanced = true
        }
        return advanced ? segments[currentIndex] : nil
    }

    var current: BitrateSegment? {
        segments.indices.contains(currentIndex) ? segments[currentIndex] : nil
    }
}
