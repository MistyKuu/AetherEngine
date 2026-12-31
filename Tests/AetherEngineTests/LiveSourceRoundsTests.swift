import CryptoKit
import Foundation
import Testing
@testable import AetherEngine

@Suite("A live source that is stuck in the past")
struct LiveSourceRoundsTests {
    private static let start = Date(timeIntervalSinceReferenceDate: 1_000)

    /// A channel whose keyframes are numbers, one every two seconds.
    private struct Channel {
        var rounds = LiveSourceRounds()
        var now = LiveSourceRoundsTests.start
        var connectedAt: Date?

        /// Airs the keyframes from `clock` on. Which of them the source was taken for stuck at, or for new.
        mutating func air(_ keyframes: Range<Int>, at clock: Double) -> [LiveSourceRounds.Finding] {
            keyframes.enumerated().map { index, keyframe in
                now += 2
                return rounds.observe(seconds: clock + Double(index) * 2, keyframe: SHA256.hash(data: Data("\(keyframe)".utf8)),
                                      connectionReplacedAt: connectedAt, now: now)
            }
        }
    }

    @Test("the second time the same stretch comes round is worth a new connection, whatever its clock does",
          arguments: [60.0, 0.0, 95_443.0], [1, 2, 5])
    func stuck(clock: Double, keyframes: Int) {
        var channel = Channel()
        _ = channel.air(0..<20, at: 1_000)
        let last = (20 - keyframes)..<20
        #expect(!channel.air(last, at: clock).contains(.stuck))
        #expect(channel.air(last, at: clock - 30).first == .stuck)
    }

    @Test("it is opened once, and again only behind new media")
    func once() {
        var channel = Channel()
        _ = channel.air(0..<20, at: 1_000)
        _ = channel.air(15..<20, at: 0)
        #expect(channel.air(15..<20, at: 0).contains(.stuck))
        channel.rounds = channel.rounds.onNewConnection()
        for _ in 0..<5 { #expect(!channel.air(15..<20, at: 0).contains(.stuck)) }
        #expect(channel.air(20..<23, at: 500).last == .newMedia)
        _ = channel.air(20..<23, at: 0)
        #expect(channel.air(20..<23, at: 0).contains(.stuck))
    }

    @Test("a channel that goes on is reported new once and leaves nothing behind")
    func goesOn() {
        var channel = Channel()
        let found = channel.air(0..<500, at: 0)
        #expect(found.filter { $0 == .newMedia }.count == 1)
        #expect(channel.rounds.newInARow.count == LiveSourceRounds.keyframesOfNewMedia)
    }

    @Test("two new keyframes are not yet new media")
    func newMedia() {
        var channel = Channel()
        _ = channel.air(0..<5, at: 0)
        _ = channel.air(0..<5, at: 0)
        #expect(channel.air(5..<7, at: 100) == [.nothing, .nothing])
        #expect(channel.air(7..<8, at: 104) == [.newMedia])
    }

    @Test("a clip that every connection airs from its beginning needs no other connection")
    func clipOnEveryConnection() {
        var channel = Channel()
        _ = channel.air(0..<7, at: 0)
        for _ in 0..<6 {
            channel.connectedAt = channel.now + 1
            #expect(!channel.air(0..<7, at: 0).contains(.stuck))
        }
    }

    @Test("a connection made long ago says nothing about a source that is stuck now")
    func oldConnection() {
        var channel = Channel()
        channel.connectedAt = channel.now
        _ = channel.air(0..<20, at: 1_000)
        _ = channel.air(15..<20, at: 0)
        #expect(channel.air(15..<20, at: 0).contains(.stuck))
    }

    @Test("files that open on the same picture and then go on are not stuck")
    func sameIdent() {
        var channel = Channel()
        for file in 1..<10 {
            #expect(!channel.air(0..<1, at: 0).contains(.stuck))
            #expect(!channel.air(file * 10..<file * 10 + 4, at: 2).contains(.stuck))
        }
    }

    @Test("a loss, and a step to new media, are no round")
    func loss() {
        var channel = Channel()
        for part in 0..<10 {
            #expect(!channel.air(part * 5..<part * 5 + 5, at: Double(part) * 40).contains(.stuck))
        }
    }

    @Test("a producer told that reopening has not helped does not ask for it")
    func spent() {
        var channel = Channel()
        channel.rounds.noteOpenedAgain()
        for _ in 0..<4 { #expect(!channel.air(0..<2, at: 0).contains(.stuck)) }
    }

    @Test("a step of a second and a half back is one, and one of ten seconds ahead")
    func steps() {
        for (seconds, isStep) in [(-1.5, true), (-1.4, false), (10.0, true), (9.9, false)] {
            var rounds = LiveSourceRounds()
            let keyframe = SHA256.hash(data: Data([1]))
            var clock = 1_000.0
            var found: [LiveSourceRounds.Finding] = []
            for _ in 0..<3 {
                found.append(rounds.observe(seconds: clock, keyframe: keyframe, connectionReplacedAt: nil, now: Self.start))
                clock += seconds
            }
            #expect(found.contains(.stuck) == isStep)
        }
    }
}
