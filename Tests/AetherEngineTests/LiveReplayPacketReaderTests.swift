import Foundation
import Testing
import AetherLibavcodec
@testable import AetherEngine

struct LiveReplayPacketReaderTests {
    struct Sample {
        var stream: Int32
        var time: Int64
        var byte: UInt8 = 1
        var corrupt = false
    }
    private func packets(_ range: Range<Int64>, byte: UInt8 = 1) -> [Sample] {
        range.flatMap { [Sample(stream: 0, time: $0, byte: byte), Sample(stream: 1, time: $0, byte: byte)] }
    }
    private func reader() -> LiveReplayPacketReader {
        .init(videoIndex: 0, audioIndex: 1, videoTimeBase: 0.1, audioTimeBase: 0.1)
    }
    private func read(_ input: [Sample], reader: LiveReplayPacketReader) throws -> [Sample] {
        var index = 0
        var result: [Sample] = []
        while let packet = try reader.read(from: {
            guard index < input.count else { return nil }
            let sample = input[index]; index += 1
            let packet = try #require(av_packet_alloc())
            #expect(av_new_packet(packet, 1) == 0)
            packet.pointee.stream_index = sample.stream
            packet.pointee.pts = sample.time; packet.pointee.dts = sample.time
            packet.pointee.data[0] = sample.byte
            if sample.corrupt { packet.pointee.flags |= AV_PKT_FLAG_CORRUPT }
            return packet
        }) {
            result.append(.init(stream: packet.pointee.stream_index, time: packet.pointee.dts,
                                byte: packet.pointee.data[0]))
            var owned: UnsafeMutablePointer<AVPacket>? = packet
            av_packet_free(&owned)
        }
        return result
    }

    @Test("repeated source reconnects do not advance the software DVR timeline twice")
    func repeatedReplay() throws {
        let input = packets(0..<40) + packets(0..<60) + packets(20..<80)
        let output = try read(input, reader: reader())
        #expect(output.map(\.time) == packets(0..<80).map(\.time))
        #expect(output.map(\.stream) == packets(0..<80).map(\.stream))
    }

    /// Two loops of a clip of 15 s that a server sends from its beginning on every connection, `pace` times as
    /// fast as live. A time step is 0.1 s.
    private func secondLoop(pace: Double) throws -> [Sample] {
        var now = 0.0
        let input = packets(0..<150) + packets(0..<150)
        var index = 0
        let source = LiveReplayPacketReader(videoIndex: 0, audioIndex: 1, videoTimeBase: 0.1, audioTimeBase: 0.1, uptime: { now })
        var shown: [Sample] = []
        while let packet = try source.read(from: {
            guard index < input.count else { return nil }
            let sample = input[index]; index += 1
            now += 0.05 / pace
            let packet = try #require(av_packet_alloc())
            #expect(av_new_packet(packet, 1) == 0)
            packet.pointee.stream_index = sample.stream
            packet.pointee.pts = sample.time; packet.pointee.dts = sample.time
            packet.pointee.data[0] = sample.byte
            return packet
        }) {
            shown.append(.init(stream: packet.pointee.stream_index, time: packet.pointee.dts))
            var owned: UnsafeMutablePointer<AVPacket>? = packet
            av_packet_free(&owned)
        }
        return shown
    }

    @Test("a clip sent anew at the pace of live is played again, with nothing left out")
    func clipFromItsBeginning() throws {
        let shown = try secondLoop(pace: 1)
        #expect(shown.map(\.time) == (packets(0..<150) + packets(0..<150)).map(\.time))
    }

    @Test("a stretch sent again faster than live is still left out")
    func replayInOnePiece() throws {
        #expect(throws: LiveReplayPacketReader.Failure.self) { try secondLoop(pace: 10) }
    }

    /// What is shown of stretches of a source with a time step of 0.1 s, each sent `pace` times as fast as live. Every
    /// picture differs, and one in five is a keyframe.
    /// A stretch that begins at one of `cut` begins with a damaged picture.
    private func shown(_ stretches: [(range: Range<Int64>, pace: Double)], cut: Set<Int64> = []) throws -> [Int64] {
        var now = 0.0
        var input: ArraySlice<(Sample, Double, Bool)> = stretches.flatMap { stretch -> [(Sample, Double, Bool)] in
            packets(stretch.range).map { ($0, stretch.pace, cut.contains($0.time) && $0.time == stretch.range.lowerBound) }
        }[...]
        let source = LiveReplayPacketReader(videoIndex: 0, audioIndex: 1, videoTimeBase: 0.1, audioTimeBase: 0.1, uptime: { now })
        var pictures: [Int64] = []
        while let packet = try source.read(from: {
            guard let (sample, pace, isCut) = input.popFirst() else { return nil }
            now += 0.05 / pace
            let packet = try #require(av_packet_alloc())
            #expect(av_new_packet(packet, 2) == 0)
            packet.pointee.stream_index = sample.stream
            packet.pointee.pts = sample.time; packet.pointee.dts = sample.time
            packet.pointee.data[0] = UInt8(sample.time % 256); packet.pointee.data[1] = UInt8(sample.time / 256)
            if sample.stream == 0, sample.time % 5 == 0 { packet.pointee.flags |= AV_PKT_FLAG_KEY }
            if isCut { packet.pointee.data[0] ^= 0xFF }
            return packet
        }) {
            if packet.pointee.stream_index == 0 { pictures.append(packet.pointee.dts) }
            var owned: UnsafeMutablePointer<AVPacket>? = packet
            av_packet_free(&owned)
        }
        return pictures
    }

    @Test("behind new media a repeat is left out again, also when the one before it was played")
    func filterComesBack() throws {
        let slow = try shown([(0..<150, 1), (100..<300, 1), (240..<400, 10)])
        #expect(slow == Array(0..<150) + Array(100..<400))
        #expect(try shown([(0..<150, 1), (100..<300, 10), (240..<400, 10)]) == Array(0..<400))
    }

    @Test("every repeat is timed from its own beginning, also when the connection cut its first picture")
    func paceBeginsWithTheRepeat() throws {
        // The line is slow in the first second of the first repeat, which says nothing about the next one.
        let shown = try shown([(0..<150, 1), (100..<112, 1), (112..<150, 10), (150..<300, 1), (240..<500, 10)], cut: [240])
        #expect(shown == Array(0..<500))
    }

    @Test("a damaged end in front of a new programme is left out")
    func damagedEndOfAProgramme() throws {
        let input = packets(100..<140) + [Sample(stream: 0, time: 140, byte: 9, corrupt: true)] + packets(0..<50, byte: 2)
        let output = try read(input, reader: reader())
        #expect(!output.contains { $0.byte == 9 })
        #expect(output.count == input.count - 1)
    }

    @Test("a final duplicate PES released after paired verification is still removed")
    func duplicateAtCompletedSeam() throws {
        let input = packets(0..<40) + packets(0..<41)
            + [Sample(stream: 0, time: 40)] + packets(41..<60)
        let output = try read(input, reader: reader())
        #expect(output.map(\.time) == packets(0..<60).map(\.time))
    }

    @Test("a new programme with reset timestamps keeps every packet")
    func timestampResetIsNotReplay() throws {
        let input = packets(0..<40) + packets(0..<50, byte: 2)
        let output = try read(input, reader: reader())
        #expect(output.count == input.count)
        #expect(output.map(\.byte) == input.map(\.byte))
    }

    @Test("timed corrupt audio beyond the old frontier stays out of a verified replay commit")
    func damagedBoundary() throws {
        let input = packets(0..<40)
            + packets(0..<30)
            + [Sample(stream: 1, time: 41, byte: 9, corrupt: true)]
            + packets(30..<50)
        let output = try read(input, reader: reader())
        #expect(!output.contains { $0.byte == 9 })
        #expect(output.count == packets(0..<50).count)
    }

    @Test("a truncated last video PES is replaced by its intact returning copy")
    func damagedFrontierBeforeReplay() throws {
        let input = packets(0..<40)
            + [Sample(stream: 0, time: 40, byte: 9, corrupt: true)]
            + packets(0..<50)
        let output = try read(input, reader: reader())
        #expect(output.map(\.time) == packets(0..<50).map(\.time))
        #expect(output.map(\.stream) == packets(0..<50).map(\.stream))
        #expect(output.allSatisfy { $0.byte == 1 }, "the damaged frontier must not poison the retained history")
    }

    @Test("a flagged video packet followed by fresh media is preserved without proof of replay")
    func ambiguousDamageKeepsFreshMedia() throws {
        let input = packets(0..<40)
            + [Sample(stream: 0, time: 40, byte: 9, corrupt: true)]
            + packets(41..<50)
        let output = try read(input, reader: reader())
        for stream: Int32 in [0, 1] {
            #expect(output.filter { $0.stream == stream }.map(\.time) == input.filter { $0.stream == stream }.map(\.time))
            #expect(output.filter { $0.stream == stream }.map(\.byte) == input.filter { $0.stream == stream }.map(\.byte))
        }
    }

    @Test("untimed fragments stay behind the damaged boundary until replay is proven", arguments: [false, true])
    func untimedOutgoingFragment(verified: Bool) throws {
        let damaged = [Sample(stream: 0, time: 40, byte: 9, corrupt: true),
                       Sample(stream: 0, time: .min, byte: 8)]
        let input = packets(0..<40) + damaged + packets(verified ? 0..<50 : 41..<50)
        let output = try read(input, reader: reader())
        if verified {
            #expect(output.map(\.time) == packets(0..<50).map(\.time))
            #expect(output.map(\.stream) == packets(0..<50).map(\.stream))
            #expect(output.allSatisfy { $0.byte == 1 })
        } else {
            // No rollback proof: preserve every packet, including the untimed one.
            #expect(output.count == input.count)
            #expect(output.filter { $0.stream == 0 }.map(\.time)
                == input.filter { $0.stream == 0 }.map(\.time))
        }
    }

    @Test("an outgoing good picture arriving after audio rollback is kept once in decode order")
    func outgoingPictureDuringDamagedBoundary() throws {
        let input = packets(0..<40)
            + [Sample(stream: 0, time: 40, byte: 9, corrupt: true),
               Sample(stream: 1, time: 0), Sample(stream: 0, time: 41)]
            + packets(0..<50)
        let output = try read(input, reader: reader())
        #expect(output.filter { $0.stream == 0 }.map(\.time) == Array(0..<50).map(Int64.init))
        #expect(output.allSatisfy { $0.byte == 1 })
    }

    @Test("an outgoing good picture before rollback cannot release a damaged video boundary")
    func outgoingPictureBeforeRollback() throws {
        let input = packets(0..<40)
            + [Sample(stream: 0, time: 40, byte: 9, corrupt: true),
               Sample(stream: 0, time: 41)]
            + packets(0..<50)
        let output = try read(input, reader: reader())
        #expect(output.filter { $0.stream == 0 }.map(\.time) == Array(0..<50).map(Int64.init))
        #expect(output.allSatisfy { $0.byte == 1 }, "a clean outgoing straggler must not release the damaged frontier before rollback")
    }

    @Test("an unverified damaged tail at EOF preserves the original media")
    func damagedTailAtEOF() throws {
        let input = packets(0..<40) + [Sample(stream: 0, time: 40, byte: 9, corrupt: true)]
        let output = try read(input, reader: reader())
        #expect(output.map(\.time) == input.map(\.time))
        #expect(output.map(\.byte) == input.map(\.byte))
    }

    @Test("interrupted verified replay is never admitted as new media")
    func interrupted() throws {
        #expect(throws: LiveReplayPacketReader.Failure.self) {
            try read(packets(0..<40) + packets(0..<30), reader: reader())
        }
    }

    @Test("explicit positioning resets history, cancellation releases quarantine")
    func resetAndCancel() throws {
        let source = reader()
        _ = try read(packets(0..<40), reader: source)
        source.reset()
        #expect(try read(packets(0..<20), reader: source).count == 40)
        #expect(try source.read(isCurrent: { false }, from: { nil }) == nil)
        #expect(try read(packets(0..<20), reader: source).count == 40)
    }
}
