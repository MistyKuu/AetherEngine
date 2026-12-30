import AetherLibavutil
import Darwin
import Foundation
import Testing
@testable import AetherEngine

/// A live source that falls silent: the open segment goes out, and a gap the clock went on through stays.
@Suite("Live source silent", .serialized, .offCooperativePool, .timeLimit(.minutes(3)))
struct LiveSilenceCutTests {
    /// Serves `bytes` as one endless answer, with a silence in front of each of the later pieces.
    private final class PausingOrigin: @unchecked Sendable {
        let url: URL
        private let listener: LoopbackListener

        init?(pieces: [Data], silence: TimeInterval) {
            guard let listener = LoopbackListener() else { return nil }
            self.listener = listener
            url = URL(string: "http://127.0.0.1:\(listener.port)/live/1.ts")!
            listener.start { fd in
                Thread.detachNewThread {
                    var request = [UInt8](repeating: 0, count: 4096)
                    _ = recv(fd, &request, request.count, 0)
                    Self.send(Data("HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\n\r\n".utf8), to: fd)
                    for (index, piece) in pieces.enumerated() {
                        if index > 0 { Thread.sleep(forTimeInterval: silence) }
                        Self.send(piece, to: fd)
                    }
                    Thread.sleep(forTimeInterval: 3)
                    close(fd)
                }
                return true
            }
        }

        func stop() { listener.stop() }

        private static func send(_ data: Data, to fd: Int32) {
            data.withUnsafeBytes { raw in
                var sent = 0
                while sent < raw.count {
                    let count = Darwin.send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                    guard count > 0 else { return }
                    sent += count
                }
            }
        }
    }

    private final class Finalized: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: [Double] = []
        private var starts: [Double] = []
        func note(duration: Double, start: Double) { lock.withLock { seconds.append(duration); starts.append(start) } }
        var durations: [Double] { lock.withLock { seconds } }
        var ends: [Double] { lock.withLock { zip(starts, seconds).map(+) } }
        var openings: [Double] { lock.withLock { starts } }
    }

    @Test("a silence is cut only once the channel plays, and only when it holds something",
          arguments: [(1.0, 3, true), (1.0, 2, false), (0.2, 3, true), (0.19, 3, false)])
    func cuts(held: Double, finalized: Int, cut: Bool) {
        #expect(LiveSilenceCut.cuts(heldSeconds: held, finalized: finalized) == cut)
    }

    @Test("a jump as long as the silence is time that passed, one longer than that is a clock that moved",
          arguments: [(3.0, 3.0, true), (3.5, 3.0, true), (3.51, 3.0, false), (1.0, 3.0, true)])
    func passed(jump: Double, silence: Double, stays: Bool) {
        #expect(LiveSilenceCut.passed(jumpSeconds: jump, silentFor: silence) == stays)
    }

    @Test("a player that holds more than two seconds waits out the pause between two bursts, and no longer",
          arguments: [(0.75, 2.01, false), (0.75, 2.0, true), (0.75, 0, true), (2.24, 8, false), (2.25, 8, true)])
    func isDue(silence: Double, depth: Double, due: Bool) {
        #expect(LiveSilenceCut.isDue(silentFor: silence, depthSeconds: depth) == due)
    }

    @Test("a silence is cut once the player runs low, not before")
    func waitsForThePlayer() async throws {
        let untouched = try await run(silence: 1.5, depth: { _ in 3 }).durations
        try #require(untouched.count == 3, "\(untouched)")
        let late = try await run(silence: 3, depth: { $0 < 1.5 ? 3 : 1 }).durations
        try #require(late.count >= 4, "\(late)")
        #expect(late[3] > 0.5 && late[3] < 1.5, "\(late)")
    }

    /// Pieces of two seconds.
    @Test("the hole is closed for a player that holds enough, and for one that stands already",
          arguments: [(6.0, false), (2.5, false), (2.49, true), (0.51, true), (0.5, false), (0, false)])
    func keepsHole(depth: Double, keeps: Bool) {
        #expect(LiveSilenceCut.keepsHole(depthSeconds: depth, segmentSeconds: 2) == keeps)
    }

    @Test("a loss on the ten second line keeps its hole in both streams", arguments: [true, false])
    func lossOnTheLine(videoFirst: Bool) {
        var pair = LiveLossPair()
        pair.kept(seconds: 9.96, from: 100, isVideo: videoFirst)
        #expect(pair.isOtherSide(seconds: 10.04, from: 101.5, isVideo: !videoFirst))
        #expect(!pair.isOtherSide(seconds: 10.04, from: 101.5, isVideo: videoFirst))
        #expect(!pair.isOtherSide(seconds: 14, from: 101.5, isVideo: !videoFirst))
        #expect(!pair.isOtherSide(seconds: 10.04, from: 105, isVideo: !videoFirst))
        pair.kept(seconds: 10.04, from: 101.5, isVideo: !videoFirst)
        #expect(!pair.isOtherSide(seconds: 9.96, from: 101.5, isVideo: videoFirst))
        #expect(!pair.isOtherSide(seconds: 10.04, from: 101.5, isVideo: !videoFirst))
    }

    /// Keyframes at 0, 10, 20 and 30 s, 32 s in all.
    private func run(silence: TimeInterval, depth: (@Sendable (TimeInterval) -> Double)? = nil) async throws -> Finalized {
        let bytes = try LongGOPTransportStreamFixture.data()
        let pause = bytes.count * 31 / 32 / 188 * 188
        let origin = try #require(PausingOrigin(pieces: [bytes[..<pause], bytes[pause...]], silence: silence))
        defer { origin.stop() }
        let demuxer = Demuxer()
        try demuxer.open(url: origin.url, isLive: true)
        let index = demuxer.videoStreamIndex
        let video = try #require(demuxer.stream(at: index))
        let sound = try #require(demuxer.stream(at: demuxer.audioStreamIndex))
        let cache = SegmentCache(forwardWindow: 32, backwardWindow: 32)
        let producer = HLSSegmentProducer(
            demuxer: demuxer, videoStreamIndex: index,
            video: .init(codecpar: UnsafePointer(video.pointee.codecpar), timeBase: video.pointee.time_base,
                         codecTagOverride: "avc1"),
            audio: .init(codecpar: UnsafePointer(sound.pointee.codecpar), timeBase: sound.pointee.time_base,
                         sourceStreamIndex: demuxer.audioStreamIndex, inputTimeBase: sound.pointee.time_base,
                         sourceTimeBase: sound.pointee.time_base, bridge: nil, stripAacAdts: true),
            cache: cache, baseIndex: 0, targetSegmentDurationSeconds: 1, videoFallbackDurationPts: 3_600,
            desiredFirstVideoTfdtPts: 0, segmentBoundaries: [], isLive: true, bufferAheadSegments: 32)
        let finalized = Finalized()
        producer.onLiveSegmentFinalized = { _, duration, start, _ in finalized.note(duration: duration, start: start) }
        if let depth {
            let started = ProcessInfo.processInfo.systemUptime
            producer.consumerDepthSeconds = { depth(ProcessInfo.processInfo.systemUptime - started) }
        }
        producer.start()
        try await Task.sleep(for: .seconds(silence + 1.5))
        producer.stop()
        demuxer.close()
        _ = producer.waitForFinish(timeout: 5)
        cache.close()
        return finalized
    }

    /// The origin says nothing more after its last piece either, which sends the rest out.
    @Test("a silence sends the open segment out where it stands")
    func silenceCutsTheOpenSegment() async throws {
        let finalized = try await run(silence: 1.5)
        let durations = finalized.durations
        try #require(durations.count == 5, "\(durations)")
        #expect(durations.prefix(3).allSatisfy { abs($0 - 10) < 0.001 })
        #expect(durations[3] > 0.5 && durations[3] < 1.5, "\(durations)")
        #expect(abs(durations[3] + durations[4] - 2) < 0.001, "the rest follows without a hole: \(durations)")
        for (end, next) in zip(finalized.ends, finalized.openings.dropFirst()) { #expect(abs(end - next) < 0.001) }
    }

    @Test("a pause between two bursts does not")
    func shortPauseCutsNothing() async throws {
        let durations = try await run(silence: 0.3).durations
        try #require(durations.count == 4, "\(durations)")
        #expect(abs(durations[3] - 2) < 0.001, "\(durations)")
    }
}
