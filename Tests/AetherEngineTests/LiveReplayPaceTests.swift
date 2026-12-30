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

    @Test("the pace of live is seen after a second, also behind a lead of two seconds")
    func live() {
        #expect(livesAt(pace: 1) == 1)
        #expect(livesAt(pace: 1, lead: 2) == 1)
        #expect(livesAt(pace: 1.9) != nil)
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
        #expect(livesAt(pace: 1, length: 2) == nil)
        #expect(livesAt(pace: 1, length: 2.1) == 1)
    }
}
