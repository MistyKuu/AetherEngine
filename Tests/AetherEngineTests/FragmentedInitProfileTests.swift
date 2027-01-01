import Foundation
import Testing
@testable import AetherEngine

/// When the fragments of another quality can go on in a stream FFmpeg opened with one init section.
@Suite("Fragmented init profile")
struct FragmentedInitProfileTests {

    /// The fixture's init with two bytes replaced `offset` bytes behind a four-character code.
    static func patched(_ data: Data, after code: String, offset: Int, with bytes: [UInt8]) throws -> Data {
        var out = data
        let at = try #require(out.range(of: Data(code.utf8))).upperBound + offset
        out.replaceSubrange(at..<at + bytes.count, with: bytes)
        return out
    }

    static func otherPicture() throws -> Data {
        try patched(FragmentedMP4LiveFixture.initSection(.video), after: "avc1", offset: 24, with: [0, 32, 0, 48])
    }

    @Test("another picture on the same tracks goes on")
    func otherPictureCarriesOn() throws {
        let opened = try #require(FragmentedInitProfile(FragmentedMP4LiveFixture.initSection(.video)))
        let next = try #require(FragmentedInitProfile(Self.otherPicture()))
        #expect(opened.picture.width == 16 && opened.picture.height == 16)
        #expect(next.picture.width == 32 && next.picture.height == 48)
        #expect(opened.picture.record == next.picture.record)
        #expect(opened.carriesOn(into: next))
    }

    @Test("another clock, track number or fragment default does not")
    func otherTracksDoNot() throws {
        let source = FragmentedMP4LiveFixture.initSection(.video)
        let opened = try #require(FragmentedInitProfile(source))
        let clock = try #require(FragmentedInitProfile(Self.patched(source, after: "mdhd", offset: 12, with: [0, 0, 0x3E, 0x80])))
        #expect(!opened.carriesOn(into: clock))
        let defaults = try #require(FragmentedInitProfile(Self.patched(source, after: "trex", offset: 12, with: [0, 0, 1, 0])))
        #expect(!opened.carriesOn(into: defaults))
    }

    /// The fixture's init with an edit list that skips `start` put in front of its `mdia`.
    private static func skipping(_ start: UInt32, delay: UInt32? = nil) throws -> Data {
        var out = FragmentedMP4LiveFixture.initSection(.video)
        if let old = out.range(of: Data("edts".utf8)) { out.replaceSubrange(old, with: Data("free".utf8)) }
        func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
            InitSegmentBoxes.bigEndian(UInt32(payload.count + 8)) + Array(type.utf8) + payload
        }
        var elst: [UInt8] = [0, 0, 0, 0]
        elst += InitSegmentBoxes.bigEndian(delay == nil ? 1 : 2)
        if let delay {
            elst += InitSegmentBoxes.bigEndian(delay)
            elst += [0xFF, 0xFF, 0xFF, 0xFF, 0, 1, 0, 0]
        }
        elst += [0, 0, 0, 0]
        elst += InitSegmentBoxes.bigEndian(start)
        elst += [0, 1, 0, 0]
        let edts = box("edts", box("elst", elst))
        let mdia = try #require(out.range(of: Data("mdia".utf8))).lowerBound - 4
        out.insert(contentsOf: edts, at: mdia)
        for box in ["moov", "trak"] {
            let at = try #require(out.range(of: Data(box.utf8))).lowerBound - 4
            let size = InitSegmentBoxes.readUInt32BE([UInt8](out), at: at) + UInt32(edts.count)
            out.replaceSubrange(at..<at + 4, with: InitSegmentBoxes.bigEndian(size))
        }
        return out
    }

    @Test("qualities that skip another start go on with their decode times moved")
    func otherOrderCarriesOn() throws {
        let ordered = try #require(FragmentedInitProfile(Self.skipping(1_024)))
        let plain = try #require(FragmentedInitProfile(Self.skipping(0)))
        #expect(ordered.skippedStart == 1_024 && plain.skippedStart == 0)
        #expect(ordered.carriesOn(into: plain) && plain.carriesOn(into: ordered))
        #expect(ordered.pictureShift(for: plain) == 1_024 && plain.pictureShift(for: ordered) == -1_024)
        let delayed = try #require(FragmentedInitProfile(Self.skipping(1_024, delay: 3_840)))
        let delayedPlain = try #require(FragmentedInitProfile(Self.skipping(0, delay: 3_840)))
        #expect(delayed.carriesOn(into: delayedPlain) && delayed.pictureShift(for: delayedPlain) == 1_024)
        #expect(!delayed.carriesOn(into: plain), "the delay would be lost")
        let segment = FragmentedMP4LiveFixture.fragment(.video, index: 1, decodeTime: 90_000)
            + FragmentedMP4LiveFixture.fragment(.video, index: 2, decodeTime: 120_000)
        let moved = try #require(ordered.moved(segment, by: 1_024))
        #expect(moved == FragmentedMP4LiveFixture.fragment(.video, index: 1, decodeTime: 91_024)
            + FragmentedMP4LiveFixture.fragment(.video, index: 2, decodeTime: 121_024))
        #expect(ordered.pictureStart(ofSegment: moved) == plain.pictureStart(ofSegment: segment))
        #expect(ordered.moved(segment, by: 0) == segment)
        #expect(ordered.moved(segment, by: -90_000) != nil)
        #expect(ordered.moved(segment, by: -90_001) == nil)
    }

    @Test("an init without a picture, or one that is cut off, says nothing")
    func unreadable() {
        #expect(FragmentedInitProfile(FragmentedMP4LiveFixture.initSection(.audio)) == nil)
        #expect(FragmentedInitProfile(Data()) == nil)
        let source = FragmentedMP4LiveFixture.initSection(.video)
        for length in stride(from: 8, to: source.count, by: 7) {
            #expect(FragmentedInitProfile(source.prefix(length)) == nil)
        }
    }

    @Test("the start of a segment is its first decode time")
    func segmentStart() throws {
        let profile = try #require(FragmentedInitProfile(FragmentedMP4LiveFixture.initSection(.video)))
        let at = { (time: Int64) in
            profile.pictureStart(ofSegment: FragmentedMP4LiveFixture.fragment(.video, index: 1, decodeTime: time))
        }
        let zero = try #require(at(0))
        #expect(try #require(at(5_000_000_000)) - zero == 5_000_000_000)
        #expect(profile.pictureStart(ofSegment: Data([0, 0, 0, 8])) == nil)
    }

    @Test("the parameter sets of an H.264 and an HEVC record come with the samples' length")
    func parameterSets() {
        let avcC: [UInt8] = [1, 0x42, 0, 0x1E, 0xFF, 0xE1, 0, 3, 0x67, 1, 2, 1, 0, 2, 0x68, 9]
        let h264 = LivePictureConfig(isHEVC: false, width: 1, height: 1, record: avcC)
        #expect(h264.lengthPrefixedParameterSets == [0, 0, 0, 3, 0x67, 1, 2, 0, 0, 0, 2, 0x68, 9])
        let head = [UInt8](repeating: 0, count: 21) + [1, 2]
        let hvcC = head + [0x20, 0, 1, 0, 2, 0x40, 1] + [0x21, 0, 1, 0, 1, 0x42]
        let hevc = LivePictureConfig(isHEVC: true, width: 1, height: 1, record: hvcC)
        #expect(hevc.lengthPrefixedParameterSets == [0, 2, 0x40, 1, 0, 1, 0x42])
        #expect(LivePictureConfig(isHEVC: false, width: 1, height: 1, record: Array(avcC.dropLast()))
            .lengthPrefixedParameterSets.isEmpty)
    }

    @Test("two encodes of one sound differ in their bitrates only")
    func soundWithoutBitrates() {
        func esds(bitrate: UInt8, config: UInt8) -> [UInt8] {
            [0, 0, 0, 0, 3, 22, 0, 1, 0, 4, 17, 0x40, 0x15, 0, 0, 0, 0, 0, 0, bitrate, 0, 0, 0, bitrate, 5, 2, config, 0x90]
        }
        #expect(FragmentedInitProfile.withoutBitrates(esds(bitrate: 1, config: 0x11)) == [0x40, 0x11, 0x90])
        #expect(FragmentedInitProfile.withoutBitrates(esds(bitrate: 1, config: 0x11))
            == FragmentedInitProfile.withoutBitrates(esds(bitrate: 9, config: 0x11)))
        #expect(FragmentedInitProfile.withoutBitrates(esds(bitrate: 1, config: 0x12)) == [0x40, 0x12, 0x90])
    }

    @Test("a picture is in effect from the keyframe its segment starts with, until the next one")
    func timeline() {
        let low = LivePictureConfig(isHEVC: false, width: 640, height: 360, record: [1])
        let high = LivePictureConfig(isHEVC: false, width: 1280, height: 720, record: [2])
        var pictures = LivePictureTimeline()
        #expect(pictures.picture(atKeyframe: 1_000, timescale: 1_000) == nil)
        pictures.announce(low, from: 5_000)
        #expect(pictures.picture(atKeyframe: 4_899, timescale: 1_000) == nil)
        #expect(pictures.picture(atKeyframe: 4_900, timescale: 1_000) == low)
        #expect(pictures.picture(atKeyframe: 90_000, timescale: 1_000) == low)
        pictures.announce(high, from: 100_000)
        pictures.announce(low, from: 200_000)
        #expect(pictures.picture(atKeyframe: 110_000, timescale: 1_000) == high)
        #expect(pictures.picture(atKeyframe: 210_001, timescale: 1_000) == high, "later than 10 s is another clock")
        #expect(pictures.picture(atKeyframe: 200_000, timescale: 1_000) == low)
    }
}
