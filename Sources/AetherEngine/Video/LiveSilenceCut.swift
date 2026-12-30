import Foundation

/// When a live source falls silent, the segment being cut holds media the player could still play.
///
/// A segment ends at the next keyframe, and during a silence there is none. A channel with a keyframe
/// every two seconds then keeps up to two seconds back, and the picture stands still while they lie in
/// the muxer. So a silence ends the open segment where it is. The one behind it opens on whatever
/// comes next, which HLS allows and a player that plays through reads as one run.
///
/// Only a session that is already playing cuts this way: the first window counts its segments, and a
/// short one would start the channel closer to the edge.
enum LiveSilenceCut {
    /// Longer than the pause between two bursts of an origin that sends about every half second.
    static let silenceSeconds: TimeInterval = 0.75
    /// How often a silence that goes on is looked at again.
    static let lookAgainSeconds: TimeInterval = 0.5
    /// A player that holds more than this needs nothing yet, and most pauses of an origin that sends in bursts
    /// end before it does. The reading is up to a second old, so at least a second is left to fetch the segment.
    static let lowDepthSeconds = 2.0
    /// Longer than the pause between two bursts. Whatever the player holds, a segment that comes now also keeps
    /// its playlist request open: five seconds without one and the request is refused (AE#446), the player
    /// falls back to asking now and then, and stands although the source has long come back.
    static let longSilenceSeconds: TimeInterval = 2.25
    /// Less than this is not worth a segment.
    static let shortestSeconds = 0.2
    /// Segments that have to be out before a silence may cut one.
    static let finalizedBefore = 3

    /// How much further than the silence the clock may have moved and still have moved with it. A source sends
    /// a little ahead of its clock or behind it, and the two ends of the silence fall between packets.
    static let clockToleranceSeconds = 0.5
    /// How long behind a silence its jump may still come: what waited with the source arrives at once.
    static let jumpFollowsSeconds: TimeInterval = 2

    /// The reading of what the player holds is up to a second old, so it says a little too much.
    static let depthToleranceSeconds = 0.5

    /// Whether a clock that stands `jumpSeconds` further behind a silence stands there because the time has
    /// passed. The media of that time are gone.
    static func passed(jumpSeconds: Double, silentFor silence: Double) -> Bool {
        jumpSeconds <= silence + clockToleranceSeconds
    }

    /// Whether the hole such a loss leaves is kept. Closing it spends what the player holds (`depthSeconds`).
    /// With enough of that left to reach the next segment nothing stands. With less the player runs dry and
    /// stands for longer than the hole to win it back. One that is dry already stands anyway, and a hole
    /// behind that would make it stand twice.
    static func keepsHole(depthSeconds: Double, segmentSeconds: Double) -> Bool {
        depthSeconds > depthToleranceSeconds && depthSeconds < segmentSeconds + depthToleranceSeconds
    }

    /// Whether a silence of `silence` seconds is cut now, for a player that holds `depthSeconds`.
    static func isDue(silentFor silence: TimeInterval, depthSeconds: Double) -> Bool {
        depthSeconds <= lowDepthSeconds || silence >= longSilenceSeconds
    }

    static func cuts(heldSeconds: Double, finalized: Int) -> Bool {
        finalized >= finalizedBefore && heldSeconds >= shortestSeconds
    }
}
