import Foundation
import os

/// The media a live HLS ingest knows it did not deliver: a segment the origin answered with 404, and the
/// ones a sliding window dropped before they were fetched.
///
/// The producer sees both as a forward jump of the clock in every stream, exactly like a source that steps
/// its clock with nothing missing. Only the ingest can tell the two apart. The reader runs ahead of the
/// producer, so a loss waits here until its jump is read.
final class LiveIngestLosses: Sendable {
    private let waiting = OSAllocatedUnfairLock(initialState: [Double]())

    func note(seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        waiting.withLock { $0.append(seconds) }
    }

    /// Whether lost media accounts for a jump of `seconds`. Losses are met in the order they happened, and
    /// neighbours leave one jump of their summed length. What it answers for is spent, along with every
    /// older loss: their jumps lie behind.
    func explains(jumpSeconds seconds: Double) -> Bool {
        // The loss is the playlist's EXTINF, the jump is the media's.
        let tolerance = LiveShortJumpCheck.sameJumpTolerance(seconds)
        return waiting.withLock { losses in
            for first in losses.indices {
                var sum = 0.0
                for last in first..<losses.endIndex {
                    sum += losses[last]
                    if abs(sum - seconds) <= tolerance {
                        losses.removeSubrange(...last)
                        return true
                    }
                    if sum > seconds + tolerance { break }
                }
            }
            return false
        }
    }
}
