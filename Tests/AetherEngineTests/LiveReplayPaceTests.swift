import Testing
@testable import AetherEngine

@Suite("The pace of a repeat")
struct LiveReplayPaceTests {
    /// When a repeat of 15 s that comes `pace` times as fast as live, behind `lead` seconds at once, is taken for live.
    private func livesAt(pace: Double, lead: Double = 0, length: Double = 15) -> Double? {
        var check = LiveReplayPace()
        for step in 0...Int(length / pace * 25) {
            let now = Double(step) / 25
            let media = lead + now * pace
            guard media < length else { return nil }
            if check.isLive(mediaSeconds: media, restSeconds: length - media, now: now) { return now }
        }
        return nil
    }

    @Test("the pace of live is seen after two seconds, also behind a lead of two seconds")
    func live() {
        #expect(livesAt(pace: 1) == 2)
        #expect(livesAt(pace: 1, lead: 2) == 2)
        #expect(livesAt(pace: 1.9) != nil)
    }

    /// A repeat of 6 s that comes in blocks of `block` seconds, `pace` times as fast as live, and begins `inside` the
    /// first block. Behind `pauseAt` the line is silent for `pause` seconds.
    private func livesInBlocks(pace: Double, block: Double, inside: Double, pauseAt: Double = .infinity, pause: Double = 0) -> Bool {
        var check = LiveReplayPace()
        for picture in 0..<150 {
            let media = Double(picture) / 25
            let arrives = ((inside + media) / block).rounded(.down) * block / pace
            let now = arrives >= pauseAt ? arrives + pause : arrives
            if check.isLive(mediaSeconds: media, restSeconds: 6 - media, now: now) { return true }
        }
        return false
    }

    @Test("blocks of a second and a half on a line three times as fast as live are no pace of live, wherever the repeat begins",
          arguments: [0, 0.3, 0.7, 1.1, 1.4])
    func blocks(inside: Double) {
        #expect(!livesInBlocks(pace: 3, block: 1.5, inside: inside))
    }

    @Test("one silence of a line five times as fast as live is no pace of live either",
          arguments: [0, 0.2, 0.3, 0.6, 0.9], [1.0, 1.2, 1.9, 2.5])
    func pause(at: Double, seconds: Double) {
        for inside in [0, 0.7, 1.4] {
            #expect(!livesInBlocks(pace: 5, block: 1.5, inside: inside, pauseAt: at, pause: seconds))
        }
    }

    @Test("a slow stretch counts from its beginning after a fast one")
    func inARow() {
        var check = LiveReplayPace()
        let seen = [(0.0, 0.0), (1.0, 1.0), (5.0, 2.0), (6.0, 3.0), (7.0, 4.0)].map { media, now in
            check.isLive(mediaSeconds: media, restSeconds: 20, now: now)
        }
        #expect(seen == [false, false, false, false, true])
    }

    @Test("twice as fast as live is a source that catches up")
    func catchesUp() {
        #expect(livesAt(pace: 2) == nil)
        #expect(livesAt(pace: 10) == nil)
    }

    @Test("behind a clock restart, four seconds of a repeat are live from two seconds on, and nothing is under a second",
          arguments: [(4.0, 4.0, true), (4.0, 2.01, true), (4.0, 2.0, false), (4.0, 0.2, false), (1.0, 1.0, true), (1.0, 0.99, false)])
    func behindARestart(media: Double, passed: Double, live: Bool) {
        #expect(LiveReplayPace.isLive(mediaSeconds: media, passedSeconds: passed) == live)
    }

    @Test("a repeat that is over in a second is waited for")
    func shortRest() {
        #expect(livesAt(pace: 1, length: 3) == nil)
        #expect(livesAt(pace: 1, length: 3.1) == 2)
    }
}
