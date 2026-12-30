import Testing
@testable import AetherEngine

@Suite("Live HLS ingest: lost media and a clock that jumped")
struct LiveIngestLossesTests {
    private static func losses(_ seconds: Double...) -> LiveIngestLosses {
        let losses = LiveIngestLosses()
        seconds.forEach(losses.note(seconds:))
        return losses
    }

    @Test("nothing lost: no jump is explained")
    func nothingLost() {
        #expect(!Self.losses().explains(jumpSeconds: 3))
    }

    @Test("a lost segment explains the jump of its length once")
    func oneSegment() {
        let losses = Self.losses(4)
        #expect(losses.explains(jumpSeconds: 4.04))
        #expect(!losses.explains(jumpSeconds: 4.04))
    }

    @Test("the length may be off by a second and not by more", arguments: [(3.0, true), (5.0, true), (2.9, false), (5.1, false)])
    func tolerance(jump: Double, explained: Bool) {
        #expect(Self.losses(4).explains(jumpSeconds: jump) == explained)
    }

    @Test("neighbouring losses leave one jump")
    func neighbours() {
        #expect(Self.losses(4, 4).explains(jumpSeconds: 8))
        #expect(Self.losses(2, 2, 2).explains(jumpSeconds: 6))
    }

    @Test("an older loss does not stand in the way of a newer one, and is spent with it")
    func olderLoss() {
        let losses = Self.losses(12, 4)
        #expect(losses.explains(jumpSeconds: 4))
        #expect(!losses.explains(jumpSeconds: 12))
    }

    @Test("a clock that jumps by another length leaves the loss waiting for its own jump")
    func otherJump() {
        let losses = Self.losses(6)
        #expect(!losses.explains(jumpSeconds: 3))
        #expect(losses.explains(jumpSeconds: 6))
    }

    @Test("behind an HLS ingest a jump from half a second up is asked about", arguments: [(0.49, false), (0.5, true), (1.0, true)])
    func shortestBehindIngest(jump: Double, asked: Bool) {
        #expect(LiveShortJumpCheck.isShortJump(jump, shortest: LiveShortJumpCheck.shortestIngestSeconds) == asked)
        #expect(!LiveShortJumpCheck.isShortJump(jump))
    }

    @Test("a jump of a second is told from a stream that plays on", arguments: [(1.0, true), (0.0, false)])
    func shortJumpOfBoth(otherJumps: Double, both: Bool) {
        var check = LiveShortJumpCheck(jumpSeconds: 1, otherStreamSeconds: 100, jumpedFromSeconds: 100,
                                       shortest: LiveShortJumpCheck.shortestIngestSeconds)
        var time = 100.0
        var verdict = LiveShortJumpCheck.Verdict.undecided
        for index in 0..<100 where verdict == .undecided {
            time += 0.032 + (index == 3 ? otherJumps : 0)
            verdict = check.otherStreamPacket(atSeconds: time)
        }
        #expect(verdict == (both ? .bothStreams : .oneStream))
    }

    @Test("a length that says nothing is not kept", arguments: [0.0, -4.0, Double.nan, Double.infinity])
    func noLength(seconds: Double) {
        #expect(!Self.losses(seconds).explains(jumpSeconds: 2))
    }

    @Test("the tracker counts what the window dropped before it was handed out")
    func windowSlid() {
        func playlist(from first: Int) -> HLSMediaPlaylist {
            HLSMediaPlaylist(
                targetDuration: 4, mediaSequence: first,
                segments: (first..<first + 6).map { HLSMediaSegment(uri: "\($0).ts", duration: 4, discontinuityBefore: false) },
                hasEndList: false, isEncrypted: false, hasUnsupportedEncryption: false, hasMap: false)
        }
        var tracker = HLSPlaylistTracker(edgeOffset: 6)
        _ = tracker.newSegments(in: playlist(from: 0))
        #expect(tracker.lastBatchSkippedSeconds == 0)
        _ = tracker.newSegments(in: playlist(from: 1))
        #expect(tracker.lastBatchSkippedSeconds == 0)
        let rejoined = tracker.newSegments(in: playlist(from: 9))
        #expect(!rejoined.isEmpty)
        #expect(tracker.lastBatchSkippedSeconds == Double(tracker.lastBatchFirstSequence! - 7) * 4)
        _ = tracker.newSegments(in: playlist(from: 10))
        #expect(tracker.lastBatchSkippedSeconds == 0)
    }
}

@Suite("Live forward jump on the ten second line")
struct LiveLongJumpPairTests {
    @Test("the stream that jumped a frame less follows the one that was rebased", arguments: [true, false])
    func follows(videoFirst: Bool) {
        var pair = LiveLongJumpPair()
        pair.rebased(seconds: 10.04, isVideo: videoFirst)
        let answer1 = pair.isOtherSide(seconds: 9.98, isVideo: videoFirst)
        #expect(!answer1)
        let answer2 = pair.isOtherSide(seconds: 9.98, isVideo: !videoFirst)
        #expect(answer2)
        let answer3 = pair.isOtherSide(seconds: 9.98, isVideo: !videoFirst)
        #expect(!answer3)
    }

    @Test("a pair that closed over the line, a short jump and a jump back wait for nobody")
    func nothingWaits() {
        var closed = LiveLongJumpPair()
        closed.rebased(seconds: 10.04, isVideo: true)
        closed.rebased(seconds: 10.02, isVideo: false)
        let answer4 = closed.isOtherSide(seconds: 9.98, isVideo: false)
        #expect(!answer4)
        let answer5 = closed.isOtherSide(seconds: 9.98, isVideo: true)
        #expect(!answer5)
        for seconds in [9.99, -30.0] {
            var short = LiveLongJumpPair()
            short.rebased(seconds: seconds, isVideo: true)
            let answer6 = short.isOtherSide(seconds: 9.98, isVideo: false)
            #expect(!answer6)
        }
    }

    @Test("sound that jumps just under the line finds the picture that jumps just over it")
    func soundFirst() {
        var check = LiveShortJumpCheck(jumpSeconds: 9.93, otherStreamSeconds: 100, jumpedFromSeconds: 100)
        let answer7 = check.otherStreamPacket(atSeconds: 110.04)
        #expect(answer7 == .bothStreams)
        var pair = LiveLongJumpPair()
        pair.rebased(seconds: 9.93, isVideo: false)
        pair.rebased(seconds: 10.04, isVideo: true)
        let answer8 = pair.isOtherSide(seconds: 9.93, isVideo: false)
        #expect(!answer8)
    }

    @Test("a jump of another length is not the other side")
    func anotherLength() {
        var pair = LiveLongJumpPair()
        pair.rebased(seconds: 30, isVideo: true)
        let answer9 = pair.isOtherSide(seconds: 9.98, isVideo: false)
        #expect(!answer9)
    }
}
