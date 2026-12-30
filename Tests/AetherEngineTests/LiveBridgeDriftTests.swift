import Foundation
import Testing
@testable import AetherEngine

@Suite("Bridged sound of a live source stays with the picture", .timeLimit(.minutes(3)))
struct LiveBridgeDriftTests {
    private func marked(_ mark: UInt8) throws -> [UInt8] {
        var bytes = [UInt8](try LongGOPTransportStreamFixture.data())
        for k in 0..<(bytes.count - 5) where bytes[k] == 0 && bytes[k + 4] == 9 && bytes[k + 3] == 1 && bytes[k + 1] == 0 && bytes[k + 2] == 0 {
            bytes[k + 5] = mark
        }
        return bytes
    }

    /// The long-GOP fixture with another byte in its access unit delimiters, or the source would seem to repeat itself.
    /// Its sound ends about a second before its picture, so there is a gap for the bridge to jump over.
    private func program(_ mark: UInt8) throws -> [UInt8] {
        let bytes = try marked(mark)
        var out: [UInt8] = [], soundEnded = false
        for at in stride(from: 0, to: bytes.count - 187, by: 188) {
            let isSound = Int(bytes[at + 1] & 0x1F) << 8 | Int(bytes[at + 2]) == 257
            if isSound, bytes[at + 1] & 0x40 != 0, at > bytes.count * 31 / 32 { soundEnded = true }
            if !(isSound && soundEnded) { out += bytes[at..<(at + 188)] }
        }
        return out
    }

    @Test("clock restarts in a row do not push the sound back")
    func restarts() async throws {
        let late = try await BridgeClockProbe.drift(over: [0x10, 0x30, 0x50, 0x70].map(program))
        // One AAC frame is 23 ms.
        #expect(late.allSatisfy { abs($0) < 0.012 }, "\(late)")
    }

    private static let soundPid = 257

    private func packets(_ bytes: [UInt8]) -> [(isSound: Bool, bytes: ArraySlice<UInt8>)] {
        stride(from: 0, to: bytes.count - 187, by: 188).map { at in
            (Int(bytes[at + 1] & 0x1F) << 8 | Int(bytes[at + 2]) == Self.soundPid, bytes[at..<(at + 188)])
        }
    }

    @Test("sound from before a clock step is not the first of a channel whose picture begins behind it")
    func joinInFrontOfAStep() async throws {
        let before = packets(try marked(0x10)), behind = packets(try marked(0x30))
        let tail = before.suffix(before.count / 32), opening = behind.prefix(behind.count / 64)
        let bytes = tail.filter { !$0.isSound } + opening.filter { !$0.isSound } + tail.filter(\.isSound)
        let first = try await BridgeClockProbe.firstSound(in: (bytes + behind.dropFirst(opening.count)).flatMap { Array($0.bytes) })
        #expect(first >= Int64(bytes.count * 188), "\(first)")
    }

    /// The fixture without the packets of `lost`, in seconds of its 32.
    private func program(without lost: [ClosedRange<Double>]) throws -> [UInt8] {
        let bytes = [UInt8](try LongGOPTransportStreamFixture.data())
        var out: [UInt8] = []
        for at in stride(from: 0, to: bytes.count - 187, by: 188) {
            let second = Double(at) / Double(bytes.count) * 32
            if !lost.contains(where: { $0.contains(second) }) { out += bytes[at..<(at + 188)] }
        }
        return out
    }

    @Test("lost media do not bring the sound forward", arguments: [[12.0...13.2], [12.0...13.2, 16.0...17.0], [12.0...15.0]])
    func losses(lost: [ClosedRange<Double>]) async throws {
        let late = try await BridgeClockProbe.lateness(in: program(without: lost))
        let last = try #require(late.last)
        // A loss of three seconds is closed in both streams, so its sound comes earlier by as much as the picture.
        if lost.contains(where: { $0.upperBound - $0.lowerBound > 2 }) {
            #expect(last < -2, "\(last)")
        } else {
            #expect(abs(last) < 0.1, "\(last)")
        }
    }
}
