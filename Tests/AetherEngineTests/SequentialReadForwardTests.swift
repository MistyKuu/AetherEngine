import Foundation
import AetherLibavcodec
import AetherLibavformat
import AetherLibavutil
import Testing
@testable import AetherEngine

/// A sequential archive that plays on the software path (interlaced) cannot seek to its start, so the
/// demuxer reads up to it. What it hands on has to be what a seek would have left: the last keyframe at
/// or before the place, and everything after it.
@Suite("Reading a sequential source up to its start")
struct SequentialReadForwardTests {
    private struct Read: Equatable {
        let stream: Int32
        let pts: Int64
        let key: Bool
    }

    private func opened() throws -> (Demuxer, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("forward-\(UUID().uuidString).ts")
        try TinyTransportStreamFixture.data.write(to: url)
        let demuxer = Demuxer()
        try demuxer.open(url: url)
        return (demuxer, url)
    }

    private func rest(of demuxer: Demuxer) throws -> [Read] {
        var all: [Read] = []
        while let packet = try demuxer.readPacket() {
            all.append(Read(stream: packet.pointee.stream_index, pts: packet.pointee.pts,
                            key: packet.pointee.flags & AV_PKT_FLAG_KEY != 0))
            var owned: UnsafeMutablePointer<AVPacket>? = packet
            trackedPacketFree(&owned)
        }
        return all
    }

    @Test("the reads go on from the last keyframe at or before the place", arguments: [0.0, 0.5, 1.0])
    func startsAtTheKeyframe(share: Double) throws {
        let (whole, first) = try opened()
        defer { whole.close(); try? FileManager.default.removeItem(at: first) }
        let video = whole.videoStreamIndex
        let all = try rest(of: whole)
        let shown = all.filter { $0.stream == video }.map(\.pts)
        let target = try #require(shown.min()) + Int64(Double(try #require(shown.max()) - shown.min()!) * share)
        let reached = try #require(all.firstIndex { $0.stream == video && $0.pts >= target })
        let start = try #require(all[...reached].lastIndex { $0.stream == video && $0.key })

        let (forward, second) = try opened()
        defer { forward.close(); try? FileManager.default.removeItem(at: second) }
        #expect(forward.readForward(to: Double(target) / 90_000, videoStream: video) == .landed)
        #expect(try rest(of: forward) == Array(all[start...]))
    }

    @Test("a source that ends first keeps its last keyframe on, a stopped session keeps nothing")
    func pastTheEnd() throws {
        let (short, first) = try opened()
        defer { short.close(); try? FileManager.default.removeItem(at: first) }
        #expect(short.readForward(to: 1_000_000, videoStream: short.videoStreamIndex) == .landed)
        let left = try rest(of: short)
        #expect(left.first?.key == true)
        #expect(left.filter { $0.stream == short.videoStreamIndex && $0.key }.count == 1)

        let (stopped, second) = try opened()
        defer { stopped.close(); try? FileManager.default.removeItem(at: second) }
        #expect(stopped.readForward(to: 1, videoStream: stopped.videoStreamIndex, isSuperseded: { true }) == .superseded)
    }
}
