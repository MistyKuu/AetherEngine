import Foundation
import Testing
import AetherLibavcodec
@testable import AetherEngine

@Suite("A live source changes the format of a stream it already sends")
struct LiveFormatChangeTests {
    private func header(objectType: Int, samplingIndex: Int, channels: Int) -> [UInt8] {
        [0xFF, 0xF1, UInt8(((objectType - 1) << 6) | (samplingIndex << 2) | (channels >> 2)),
         UInt8((channels & 3) << 6), 0, 0x1F, 0xFC]
    }

    private func config(_ bytes: [UInt8]) -> [UInt8]? {
        bytes.withUnsafeBytes { LiveFormatChange.audioSpecificConfig(adts: $0) }
    }

    @Test("an ADTS header gives the config the muxer writes")
    func adtsConfig() {
        #expect(config(header(objectType: 2, samplingIndex: 3, channels: 2)) == [0x11, 0x90])
        #expect(config(header(objectType: 2, samplingIndex: 4, channels: 2)) == [0x12, 0x10])
        #expect(config(header(objectType: 2, samplingIndex: 3, channels: 6)) == [0x11, 0xB0])
        #expect(config(header(objectType: 2, samplingIndex: 13, channels: 2)) == nil)
        #expect(config(header(objectType: 2, samplingIndex: 3, channels: 0)) == nil)
        #expect(config([0x0B, 0x77, 0, 0, 0, 0, 0]) == nil)
        #expect(config([0xFF, 0xF1, 0x4C]) == nil)
    }

    @Test("the config reads back as rate and channels")
    func configFormat() {
        #expect(LiveFormatChange.format(ofConfig: [0x11, 0x90])! == (48_000, 2))
        #expect(LiveFormatChange.format(ofConfig: [0x12, 0x10])! == (44_100, 2))
        #expect(LiveFormatChange.format(ofConfig: [0x11, 0xB0])! == (48_000, 6))
        #expect(LiveFormatChange.format(ofConfig: [0x11, 0xB8])! == (48_000, 8))
        #expect(LiveFormatChange.format(ofConfig: [0x11]) == nil)
    }

    @Test("the layers of MPEG audio are one codec, everything else is its own")
    func soundFamilies() {
        #expect(HLSSegmentProducer.soundFamily(AV_CODEC_ID_MP2) == HLSSegmentProducer.soundFamily(AV_CODEC_ID_MP3))
        #expect(HLSSegmentProducer.soundFamily(AV_CODEC_ID_AC3) != HLSSegmentProducer.soundFamily(AV_CODEC_ID_EAC3))
        #expect(HLSSegmentProducer.soundFamily(AV_CODEC_ID_AAC) != HLSSegmentProducer.soundFamily(AV_CODEC_ID_AAC_LATM))
    }

    @Test("one damaged header is no change, three in a row are")
    func gate() {
        var gate = AACFormatGate()
        let current: [UInt8] = [0x11, 0x90], next: [UInt8] = [0x12, 0x10], other: [UInt8] = [0x11, 0xB0]
        var answers: [Bool] = []
        for incoming in [next, current, next, next, next, other] { answers.append(gate.confirms(incoming, from: current)) }
        #expect(answers == [false, false, false, false, true, false])
    }

    @Test("HEVC parameter sets are taken from the head of a keyframe, and only when complete")
    func hevcSets() {
        let vps: [UInt8] = [0x40, 0x01, 0x0C], sps: [UInt8] = [0x42, 0x01, 0x01], pps: [UInt8] = [0x44, 0x01, 0xC1]
        let slice: [UInt8] = [0x26, 0x01, 0xAF]
        let mark: [UInt8] = [0, 0, 0, 1]
        func sets(_ nals: [[UInt8]]) -> [UInt8]? {
            nals.flatMap { mark + $0 }.withUnsafeBufferPointer { LiveFormatChange.hevcParameterSets(annexB: $0) }
        }
        #expect(sets([[0x46, 0x01, 0x10], vps, sps, pps, slice]) == mark + vps + mark + sps + mark + pps)
        #expect(sets([vps, sps, slice]) == nil)
        #expect(sets([slice, vps, sps, pps]) == nil)
    }

    @Test("sound that would land on written sound is dropped, a gap or one frame is not")
    func overlap() {
        func drops(_ first: Double, _ written: Double) -> Bool {
            HLSSegmentProducer.dropsOverlap(firstOutput: first, writtenTo: written, frame: 0.02)
        }
        #expect(drops(20, 21.3))
        #expect(!drops(20, 18.7))
        #expect(!drops(20, 20))
        #expect(!HLSSegmentProducer.dropsOverlap(firstOutput: 1, writtenTo: 1.25, frame: 0.25))
        #expect(HLSSegmentProducer.dropsOverlap(firstOutput: 1, writtenTo: 1.5, frame: 0.25))
        #expect(HLSSegmentProducer.dropsOverlap(firstOutput: 0, writtenTo: 30, frame: 0.25))
        #expect(!HLSSegmentProducer.dropsOverlap(firstOutput: 0, writtenTo: 30.5, frame: 0.25))
    }

    @Test("a source that repeats itself is opened again three times in five minutes, not more")
    func replayBudget() {
        var budget = ReplayReopenBudget()
        budget.note(now: 0)
        budget.note(now: 20)
        #expect(!budget.isSpent(now: 21))
        budget.note(now: 40)
        #expect(budget.isSpent(now: 40))
        #expect(budget.isSpent(now: 299))
        #expect(!budget.isSpent(now: 300))
    }
}
