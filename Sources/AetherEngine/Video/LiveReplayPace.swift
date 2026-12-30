import Foundation

/// How fast a source sends again what it has sent before.
///
/// An origin that steps back on a new connection sends what is past in one piece and then goes on. One that airs
/// a short clip from its beginning on every connection, a notice that the channel is off, sends the same packets
/// at the pace of live, and there is nothing new behind them: leaving them out leaves nothing to show.
struct LiveReplayPace {
    /// Less than this many times faster than live is live. A server may send its first seconds ahead.
    static let minimumPace = 2.0
    static let windowSeconds: TimeInterval = 1
    /// Windows in a row. The reader hands over what has come in blocks of 256 KB, seconds of a thin channel: a
    /// window that begins inside one, or that a line falls silent in, is slow on any line. The next one is not.
    static let windowsInARow = 2
    /// A repeat that ends this soon is waited for all the same.
    static let shortRestSeconds = 1.0

    /// Whether `mediaSeconds` of a repeat that took `passedSeconds` to come were sent at the pace of live. Too little
    /// time says nothing, and a buffer sent again in one piece takes next to none.
    static func isLive(mediaSeconds: Double, passedSeconds: Double) -> Bool {
        passedSeconds >= windowSeconds && mediaSeconds < passedSeconds * minimumPace
    }

    private var window: (began: TimeInterval, mediaSeconds: Double)?
    private var slowWindows = 0

    mutating func reset() { self = Self() }

    /// One repeated picture at `mediaSeconds` of the source clock, with `restSeconds` of the repeat still to come.
    /// Whether the repeat comes at the pace of live.
    mutating func isLive(mediaSeconds: Double, restSeconds: Double, now: TimeInterval) -> Bool {
        guard let window else {
            self.window = (now, mediaSeconds)
            return false
        }
        let passed = now - window.began
        guard passed >= Self.windowSeconds else { return false }
        self.window = (now, mediaSeconds)
        let isSlow = Self.isLive(mediaSeconds: mediaSeconds - window.mediaSeconds, passedSeconds: passed)
        slowWindows = isSlow ? slowWindows + 1 : 0
        return slowWindows >= Self.windowsInARow && restSeconds > Self.shortRestSeconds
    }
}
