import Testing
@testable import AetherEngine

@Suite("Holes a bridge is told about")
struct BridgedSoundHolesTests {
    private static let frame = 0.025

    private func run(from start: Double, _ count: Int) -> [Double] { (0..<count).map { start + Double($0) * Self.frame } }

    /// The holes found in packets that start at `starts`, and behind how many packets.
    private func found(_ starts: [Double], picture: (seconds: Double, from: Double, behind: Int)? = nil) -> [(seconds: Double, behind: Int)] {
        var holes = BridgedSoundHoles(shortestSeconds: 0.25)
        var found: [(seconds: Double, behind: Int)] = []
        for (index, start) in starts.enumerated() {
            if let picture, picture.behind == index, let hole = holes.pictureMisses(seconds: picture.seconds, from: picture.from) {
                found.append((hole, index))
            }
            if let hole = holes.observe(startSeconds: start, durationSeconds: Self.frame) { found.append((hole, index + 1)) }
        }
        return found
    }

    @Test("a loss the picture shares counts at once, whichever stream meets it first", arguments: [60, 85])
    func sharedLoss(behind: Int) throws {
        let result = found(run(from: 0, 80) + run(from: 5, 80), picture: (3.1, 1.7, behind))
        try #require(result.count == 1)
        #expect(abs(result[0].seconds - 3) < 0.001)
        #expect(result[0].behind == max(81, behind))
    }

    @Test("a loss of the sound alone counts when the sound has gone on for a second")
    func soundAlone() throws {
        let result = found(run(from: 0, 80) + run(from: 5, 80))
        try #require(result.count == 1)
        #expect(abs(result[0].seconds - 3) < 0.001)
        #expect(result[0].behind == 120)
    }

    @Test("frames that share one wrong timestamp are no hole", arguments: [1.0, -1.0, 9.0], [1, 14, 28])
    func wrongTimestamp(off: Double, frames: Int) {
        var starts = run(from: 0, 300)
        for index in 100..<(100 + frames) { starts[index] += off }
        #expect(found(starts).isEmpty)
        #expect(found(starts, picture: (4, 2.5, 90)).isEmpty)
    }

    @Test("a clock that goes back a little and stays there is followed, and the next loss has its own length")
    func goesBack() throws {
        let result = found(run(from: 10, 80) + run(from: 11.6, 80) + run(from: 15.6, 80))
        try #require(result.count == 1)
        #expect(abs(result[0].seconds - 2) < 0.001)
    }

    @Test("a track that finds its length in the first second has no hole there")
    func settles() {
        #expect(found(run(from: 0, 10) + run(from: 0.55, 200)).isEmpty)
        #expect(found(run(from: 0, 40) + run(from: 1.3, 80)).count == 1)
    }

    @Test("behind a rebase the track is measured anew, and is settled at once")
    func rebase() {
        var holes = BridgedSoundHoles(shortestSeconds: 0.25)
        for start in run(from: 100, 80) { #expect(holes.observe(startSeconds: start, durationSeconds: Self.frame) == nil) }
        holes.reset()
        #expect(holes.observe(startSeconds: 4, durationSeconds: Self.frame) == nil)
        #expect(holes.observe(startSeconds: 5, durationSeconds: Self.frame) == nil)
        #expect(abs((holes.pictureMisses(seconds: 1, from: 4) ?? 0) - 0.975) < 0.001)
    }
}
