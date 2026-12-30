import Foundation
import os

/// How far the first segment of a live HLS join is, while its bytes are played as they arrive.
///
/// AVPlayer reads a live playlist when it opens it and then not again for half a target duration. What the
/// first playlist lists has to last that long, and by the second reading the next upstream segment has to be
/// there. A segment read as it arrives lets the first playlist go out before either is true, and the picture
/// stands a few seconds after it started.
final class LiveJoinDownload: Sendable {
    struct Progress: Equatable, Sendable {
        /// The upstream's EXTINF of the segment.
        let segmentSeconds: Double
        /// Since the segment was asked for.
        let elapsed: Double
        /// Since its last byte, nil while it is still arriving.
        let sinceEnd: Double?
    }

    private struct State {
        var segmentSeconds = 0.0
        var startedAt: Double?
        var endedAt: Double?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

    func began(segmentSeconds: Double) {
        state.withLock { $0 = State(segmentSeconds: segmentSeconds, startedAt: Self.now()) }
    }

    func ended() {
        state.withLock { if $0.startedAt != nil, $0.endedAt == nil { $0.endedAt = Self.now() } }
    }

    /// Nil when the join did not start with a segment read as it arrives.
    var progress: Progress? {
        let now = Self.now()
        return state.withLock { state in
            state.startedAt.map {
                Progress(segmentSeconds: state.segmentSeconds, elapsed: now - $0, sinceEnd: state.endedAt.map { now - $0 })
            }
        }
    }

    /// AVPlayer's second reading comes this share of a target duration after the first.
    static let secondReadingShare = 0.5
    /// What the list holds beyond that reading: the reading itself takes a moment.
    static let readingMarginSeconds = 0.5
    /// How long after the last byte the cutter may still be closing segments out of it.
    static let cutterCatchUpSeconds = 0.2

    /// Whether a list of `listedSeconds` waits. It never waits past the end of the segment plus
    /// `cutterCatchUpSeconds`: that is where a segment fetched whole is served.
    static func holdsFirstList(listedSeconds: Double, targetDuration: Int, progress: Progress) -> Bool {
        let secondReading = Double(targetDuration) * secondReadingShare
        let lasts = listedSeconds >= secondReading + readingMarginSeconds
        if let sinceEnd = progress.sinceEnd { return !lasts && sinceEnd < cutterCatchUpSeconds }
        guard lasts, listedSeconds > 0 else { return true }
        let wholeSegment = progress.elapsed * max(1, progress.segmentSeconds / listedSeconds)
        return 2 * wholeSegment > progress.elapsed + secondReading
    }
}
