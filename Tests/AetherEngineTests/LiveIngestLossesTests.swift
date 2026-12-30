import Foundation
import Testing
@testable import AetherEngine

@Suite("Live HLS ingest: lost media and a clock that jumped")
struct LiveIngestLossesTests {
    private static func losses(_ places: (byte: Int64, segment: Int)...) -> LiveIngestLosses {
        let losses = LiveIngestLosses()
        for place in places { losses.note(beforeByte: place.byte, segment: place.segment) }
        return losses
    }

    @Test("nothing lost: no packet is behind a loss")
    func nothingLost() {
        #expect(!Self.losses().lie(after: -1, upTo: .max))
        #expect(!Self.losses().lieAt(segmentsRead: 0))
    }

    @Test("a loss lies between the last packet in front of it and the first behind it, in every stream")
    func between() {
        let losses = Self.losses((1000, 0))
        #expect(losses.lie(after: 900, upTo: 1000))
        #expect(losses.lie(after: 700, upTo: 1300))
        #expect(!losses.lie(after: 1000, upTo: 1300))
        #expect(!losses.lie(after: 700, upTo: 999))
    }

    @Test("a loss beside one jump says nothing about the next one")
    func besideJump() {
        let losses = Self.losses((1000, 0))
        #expect(losses.lie(after: 990, upTo: 1010))
        #expect(!losses.lie(after: 1990, upTo: 2010))
    }

    @Test("without places a loss counts in the segment behind it and one more", arguments: [(2, false), (3, true), (4, true), (5, false)])
    func bySegment(segmentsRead: Int, there: Bool) {
        #expect(Self.losses((0, 3)).lieAt(segmentsRead: segmentsRead) == there)
    }

    @Test("old losses make room")
    func bounded() {
        let losses = LiveIngestLosses()
        for index in 0...LiveIngestLosses.kept { losses.note(beforeByte: Int64(index) * 10, segment: index) }
        #expect(!losses.lie(after: -1, upTo: 9))
        #expect(losses.lie(after: 1, upTo: 10))
    }

    @Test("the FIFO says where the next byte lands and how many segments went through")
    func place() {
        let fifo = ByteFIFO(capacity: 1024)
        #expect(fifo.write(Data(count: 10)))
        #expect(fifo.write(Data(count: 5), endsSegment: true))
        #expect(fifo.place == (15, 1, 0))
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { _ = fifo.read(into: $0.baseAddress!, maxLength: 64) }
        #expect(fifo.place == (15, 1, 1))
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

    @Test("the tracker says when the window dropped segments in front of a batch")
    func windowSlid() {
        func playlist(from first: Int) -> HLSMediaPlaylist {
            HLSMediaPlaylist(
                targetDuration: 4, mediaSequence: first,
                segments: (first..<first + 6).map { HLSMediaSegment(uri: "\($0).ts", duration: 4, discontinuityBefore: false) },
                hasEndList: false, isEncrypted: false, hasUnsupportedEncryption: false, hasMap: false)
        }
        var tracker = HLSPlaylistTracker(edgeOffset: 6)
        _ = tracker.newSegments(in: playlist(from: 0))
        #expect(!tracker.lastBatchSkippedSegments)
        _ = tracker.newSegments(in: playlist(from: 1))
        #expect(!tracker.lastBatchSkippedSegments)
        let rejoined = tracker.newSegments(in: playlist(from: 9))
        #expect(!rejoined.isEmpty)
        #expect(tracker.lastBatchSkippedSegments)
        _ = tracker.newSegments(in: playlist(from: 10))
        #expect(!tracker.lastBatchSkippedSegments)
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
        pair.rebased(seconds: 9.98, isVideo: !videoFirst)
        let answer3 = pair.isOtherSide(seconds: 9.98, isVideo: !videoFirst)
        #expect(!answer3)
    }

    @Test("every jump of a row moves both, whichever stream comes first", arguments: [true, false])
    func inARow(longFirst: Bool) {
        var pair = LiveLongJumpPair()
        for _ in 0..<5 {
            pair.rebased(seconds: 10.04, isVideo: longFirst)
            let follows = pair.isOtherSide(seconds: 9.94, isVideo: !longFirst)
            #expect(follows)
            pair.rebased(seconds: 9.94, isVideo: !longFirst)
        }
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
