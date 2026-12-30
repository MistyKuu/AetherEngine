import Foundation

/// Finds the holes a live source leaves in the picture: the clock runs over them, the last picture stands, and
/// no phase of the engine changes. Measured on the source's packets, so a stream that shows a picture every
/// second has none.
struct LivePictureHoles {
    /// Shorter ones pass for a dropped picture or two.
    static let shortestSeconds = 0.5

    private var packets = VideoPacketProgress()

    /// The hole in front of the packet at `seconds` of source time, nil when there is none or the timeline was
    /// rebased over it.
    mutating func observe(_ seconds: Double, rebased: Bool) -> Double? {
        guard let gap = packets.observe(seconds), !rebased else { return nil }
        let hole = gap.seconds - gap.cadence
        return hole >= Self.shortestSeconds ? hole : nil
    }
}
