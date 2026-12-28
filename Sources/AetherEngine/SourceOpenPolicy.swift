import Foundation

/// HTTP VOD startup policy. These budgets bound the initial data wait and the entire fallback
/// recovery respectively, not decoding, seeking, or the lifetime of playback. An unanswered
/// data request retries once within `sizeProbeTimeout`, retaining the recovered body. If neither
/// request answers, opening fails instead of classifying the source as forward-only. Size-only
/// discovery remains available for responses that actually arrive without a usable length.
public struct SourceOpenPolicy: Sendable, Equatable {
    public let firstByteTimeout: TimeInterval
    public let sizeProbeTimeout: TimeInterval

    /// Shorter budgets reach an alternate request shape sooner, but can abandon a slow healthy
    /// request. Nonfinite/nonpositive values use the defaults; values above 120 seconds are capped.
    public init(firstByteTimeout: TimeInterval = 15, sizeProbeTimeout: TimeInterval = 25) {
        self.firstByteTimeout = Self.normalized(firstByteTimeout, fallback: 15)
        self.sizeProbeTimeout = Self.normalized(sizeProbeTimeout, fallback: 25)
    }

    /// How long an opening waits for its first byte. A live source never waits less than the default:
    /// a restreaming server that has to start the channel first accepts the viewer and stays silent
    /// until it has, and dropping that connection makes it stop the channel again.
    func firstByteBudget(isLive: Bool) -> TimeInterval {
        isLive ? max(Self.shortestLiveFirstByte, firstByteTimeout) : firstByteTimeout
    }

    static let shortestLiveFirstByte: TimeInterval = 15

    /// The policy of a live reopen. The long first-byte wait is for a channel the server still has to start;
    /// one that already played gets the next attempt after the default wait.
    var forLiveReopen: SourceOpenPolicy {
        SourceOpenPolicy(firstByteTimeout: Self.shortestLiveFirstByte, sizeProbeTimeout: sizeProbeTimeout)
    }

    private static func normalized(_ value: TimeInterval, fallback: TimeInterval) -> TimeInterval {
        value.isFinite && value > 0 ? min(120, value) : fallback
    }
}
