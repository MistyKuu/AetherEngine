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
