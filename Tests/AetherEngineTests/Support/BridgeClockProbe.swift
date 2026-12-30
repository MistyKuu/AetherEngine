import AetherLibavcodec
import AetherLibavutil
import Foundation
import Testing
@testable import AetherEngine

/// Where a bridge plays the sound of a live source. A bridge plays everything it is fed back to back, so its place is
/// what it was fed so far plus the jumps it was told to make. The packets go on to a real bridge.
final class BridgeClockProbe: AudioTranscodingBridge, @unchecked Sendable {
    private let inner: AudioBridge
    private let tickSeconds: Double
    private let sampleRate: Double
    private let lock = NSLock()
    private var played = 0.0
    private var _fed: [(byte: Int64, played: Double)] = []

    init(_ inner: AudioBridge, sourceTimeBase: AVRational, sampleRate: Int32) {
        self.inner = inner
        self.sampleRate = Double(sampleRate)
        tickSeconds = Double(sourceTimeBase.num) / Double(sourceTimeBase.den)
    }

    var fed: [(byte: Int64, played: Double)] { lock.withLock { _fed } }
    private var _starts = 0
    /// How often it was told to begin anew.
    var starts: Int { lock.withLock { _starts } }

    func feed(packet: UnsafePointer<AVPacket>) throws -> [UnsafeMutablePointer<AVPacket>] {
        lock.withLock {
            if packet.pointee.pos >= 0 { _fed.append((packet.pointee.pos, played)) }
            // A bridge counts samples. The duration is a frame of them, cut to whole ticks.
            played += (Double(packet.pointee.duration) * tickSeconds * sampleRate).rounded() / sampleRate
        }
        return try inner.feed(packet: packet)
    }

    func noteTimelineJump(deltaSeconds: Double) {
        // AudioBridge cannot go back either.
        lock.withLock { played += max(0, deltaSeconds) }
        inner.noteTimelineJump(deltaSeconds: deltaSeconds)
    }

    var encoderCodecpar: UnsafeMutablePointer<AVCodecParameters>? { inner.encoderCodecpar }
    var encoderTimeBase: AVRational { inner.encoderTimeBase }
    var soundSampleEntryOverride: Data? { inner.soundSampleEntryOverride }
    var servedChannelCount: Int? { inner.servedChannelCount }
    var peakOutputBitRate: Int64 { inner.peakOutputBitRate }
    func settle() -> [UnsafeMutablePointer<AVPacket>] { inner.settle() }
    func flush() -> [UnsafeMutablePointer<AVPacket>] { inner.flush() }
    func startSegment() {
        lock.withLock { _starts += 1 }
        inner.startSegment()
    }
    func setFillsSourceGaps(_ on: Bool) { inner.setFillsSourceGaps(on) }
    func takeFilledGaps() -> [AudioBridge.FilledGap] { inner.takeFilledGaps() }
    func close() { inner.close() }
    var feedStats: AudioBridge.FeedStats { inner.feedStats }
    var liveBytes: AudioBridge.LiveBytes { inner.liveBytes }
    var fifoSampleCount: Int { inner.fifoSampleCount }
    var outputBytesLifetime: Int64 { inner.outputBytesLifetime }
    var objectAudioActivity: ObjectAudioActivity? { inner.objectAudioActivity }

    /// Runs the native pump over `programs`, one behind the other, with the last audio stream bridged. Returns how far
    /// the sound at the end of each program is behind its picture, compared with the first program.
    static func drift(over programs: [[UInt8]]) async throws -> [Double] {
        let run = try await run(over: programs)
        var late: [Double] = []
        for (k, start) in run.starts.enumerated() {
            let next = k + 1 < run.starts.count ? run.starts[k + 1] : run.bytes
            let last = try #require(run.fed.last { $0.byte >= start && $0.byte < next && run.times[k][$0.byte - Int64(start)] != nil })
            late.append(last.played - (run.pictureAt[k] + (run.times[k][last.byte - Int64(start)] ?? 0)))
        }
        return late.map { $0 - late[0] }
    }

    /// How far every sound packet of one program is behind its own time, compared with the first one.
    static func lateness(in program: [UInt8]) async throws -> [Double] {
        let run = try await run(over: [program])
        let late = run.fed.compactMap { fed in run.times[0][fed.byte].map { fed.played - $0 } }
        let first = try #require(late.first)
        return late.map { $0 - first }
    }

    /// Where in `bytes` the first sound packet begins that the bridge was fed.
    static func firstSound(in bytes: [UInt8]) async throws -> Int64 {
        try #require(try await run(over: [bytes]).fed.first).byte
    }

    private struct Run {
        let fed: [(byte: Int64, played: Double)]
        let starts: [Int]
        let pictureAt: [Double]
        let times: [[Int64: Double]]
        let bytes: Int
    }

    private static func run(over programs: [[UInt8]]) async throws -> Run {
        let frame = 0.04
        var starts: [Int] = [], pictureAt: [Double] = [], times: [[Int64: Double]] = []
        var bytes = 0, picture = 0.0
        for program in programs {
            let demuxer = Demuxer()
            try demuxer.open(reader: ProbeRecordingReader(data: Data(program)), formatHint: "mpegts", isLive: true)
            defer { demuxer.close() }
            var stamps: [Int64: Double] = [:], first = Double.infinity, last = -Double.infinity
            while let packet = try demuxer.readPacket() {
                defer {
                    var owned: UnsafeMutablePointer<AVPacket>? = packet
                    trackedPacketFree(&owned)
                }
                guard packet.pointee.dts != Int64.min else { continue }
                let seconds = Double(packet.pointee.dts) / 90_000
                if packet.pointee.stream_index == demuxer.videoStreamIndex {
                    first = min(first, seconds)
                    last = max(last, seconds)
                } else if packet.pointee.pos >= 0 {
                    stamps[packet.pointee.pos] = seconds
                }
            }
            starts.append(bytes)
            pictureAt.append(picture - first)
            times.append(stamps)
            bytes += program.count
            picture += last - first + frame
        }
        let demuxer = Demuxer()
        try demuxer.open(reader: ProbeRecordingReader(data: Data(programs.flatMap { $0 })), formatHint: "mpegts", isLive: true)
        defer { demuxer.close() }
        let index = try #require(demuxer.audioTrackInfos().map { Int32($0.id) }.max())
        let video = try #require(demuxer.stream(at: demuxer.videoStreamIndex)), sound = try #require(demuxer.stream(at: index))
        let real = try AudioBridge(srcCodecpar: sound.pointee.codecpar, srcTimeBase: sound.pointee.time_base, mode: .surroundCompat)
        defer { real.close() }
        let probe = BridgeClockProbe(real, sourceTimeBase: sound.pointee.time_base,
                                     sampleRate: sound.pointee.codecpar.pointee.sample_rate)
        let cache = SegmentCache(forwardWindow: 256, backwardWindow: 256)
        defer { cache.close() }
        let producer = HLSSegmentProducer(
            demuxer: demuxer, videoStreamIndex: demuxer.videoStreamIndex,
            video: .init(codecpar: UnsafePointer(video.pointee.codecpar), timeBase: video.pointee.time_base, codecTagOverride: "avc1"),
            audio: .init(codecpar: UnsafePointer(try #require(real.encoderCodecpar)), timeBase: real.encoderTimeBase,
                         sourceStreamIndex: index, inputTimeBase: real.encoderTimeBase,
                         sourceTimeBase: sound.pointee.time_base, bridge: probe),
            cache: cache, targetSegmentDurationSeconds: 1, videoFallbackDurationPts: 3_600, desiredFirstVideoTfdtPts: 0,
            segmentBoundaries: [], isLive: true, bufferAheadSegments: 256)
        let end = Ended()
        producer.onLiveSegmentFinalized = { _, _, _, _ in }
        producer.onPumpFinished = { _ in end.set() }
        producer.start()
        try await waitFor { end.isSet }
        return Run(fed: probe.fed, starts: starts, pictureAt: pictureAt, times: times, bytes: bytes)
    }

    private final class Ended: @unchecked Sendable {
        private let lock = NSLock()
        private var ended = false
        func set() { lock.withLock { ended = true } }
        var isSet: Bool { lock.withLock { ended } }
    }
}
