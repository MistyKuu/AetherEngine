import Testing
import Foundation
import AetherLibavutil
import AetherLibavcodec
import AetherLibavformat
@testable import AetherEngine

@Suite("Streams of sections stay out of the stream analysis", .timeLimit(.minutes(3)))
struct SectionStreamParkTests {

    @Test("every stream type that carries sections",
          arguments: [0x05, 0x0A, 0x0B, 0x0C, 0x0D, 0x13, 0x14, 0x16, 0x17, 0x18, 0x19] as [UInt32])
    func sectionTypes(streamType: UInt32) {
        #expect(SectionStreamPark.needsNoProbe(streamType: streamType, codecID: AV_CODEC_ID_NONE,
                                               codecType: AVMEDIA_TYPE_UNKNOWN))
    }

    @Test("a stream type that may carry audio, video or subtitles is left to the analysis",
          arguments: [0x00, 0x02, 0x06, 0x0F, 0x11, 0x15, 0x1B, 0x24, 0x80, 0x81, 0x86, 0x87, 0x90, 0xC0] as [UInt32])
    func otherTypes(streamType: UInt32) {
        #expect(!SectionStreamPark.needsNoProbe(streamType: streamType, codecID: AV_CODEC_ID_NONE,
                                                codecType: AVMEDIA_TYPE_UNKNOWN))
    }

    @Test("a stream a descriptor has named is left to the analysis")
    func namedStreams() {
        #expect(!SectionStreamPark.needsNoProbe(streamType: 0x0B, codecID: AV_CODEC_ID_AC3,
                                                codecType: AVMEDIA_TYPE_AUDIO))
        #expect(!SectionStreamPark.needsNoProbe(streamType: 0x0D, codecID: AV_CODEC_ID_DVB_SUBTITLE,
                                                codecType: AVMEDIA_TYPE_SUBTITLE))
        #expect(!SectionStreamPark.needsNoProbe(streamType: 0x0B, codecID: AV_CODEC_ID_AC3,
                                                codecType: AVMEDIA_TYPE_UNKNOWN))
        #expect(!SectionStreamPark.needsNoProbe(streamType: 0x0B, codecID: AV_CODEC_ID_NONE,
                                                codecType: AVMEDIA_TYPE_DATA))
    }

    @Test("a carousel stream costs the analysis nothing, known at open or added during the pass",
          arguments: [false, true], [false, true])
    func carouselDoesNotExtendTheProbe(inSecondTable: Bool, carriesSections: Bool) throws {
        try expectQuickOpen(.init(type: 0x0B, inSecondTable: inSecondTable, carriesSections: carriesSections),
                            streamTypeAfter: inSecondTable && carriesSections ? AVMEDIA_TYPE_UNKNOWN : AVMEDIA_TYPE_DATA)
    }

    @Test("private sections seen before the PMT that declares them cost the analysis nothing")
    func sectionsBeforeTheirTable() throws {
        try expectQuickOpen(.init(type: 0x05, inSecondTable: true, carriesSections: true),
                            streamTypeAfter: AVMEDIA_TYPE_UNKNOWN)
    }

    @Test("private sections declared at open stay the data stream they were")
    func sectionsDeclaredAtOpen() throws {
        try expectQuickOpen(.init(type: 0x05), streamTypeAfter: AVMEDIA_TYPE_DATA)
    }

    @Test("an unnamed private stream is still waited for")
    func privateStreamKeepsTheProbe() throws {
        let ts = SyntheticTS.broadcast(accessUnits: 3000, extra: .init(type: 0x90))
        let opened = try open(ts)
        defer { opened.demuxer.close() }
        #expect(opened.reader.highWaterMark > 1_000_000)
    }

    @Test("the audio track beside a carousel stream is found as before")
    func otherStreamsKeepTheirHandling() throws {
        let ts = SyntheticTS.broadcast(accessUnits: 3000, audio: .ac4, extra: .init(type: 0x0B))
        let opened = try open(ts)
        defer { opened.demuxer.close() }
        #expect(opened.demuxer.unresolvableAudioStreams == [.init(index: 1, codec: "ac4")])
        #expect(opened.demuxer.audioTrackInfos().map(\.codec) == ["ac4"])
        #expect(opened.reader.highWaterMark < 1_000_000)
    }

    @Test("an S302M track costs the analysis nothing, and its channels come from its first packet")
    func professionalSound() throws {
        let ts = SyntheticTS.broadcast(accessUnits: 3000, audio: .s302m)
        let opened = try open(ts)
        defer { opened.demuxer.close() }
        #expect(opened.reader.highWaterMark < 1_000_000)
        #expect(opened.demuxer.unresolvableAudioStreams.isEmpty)
        let sound = try #require(opened.demuxer.stream(at: 1)?.pointee.codecpar)
        #expect(sound.pointee.codec_type == AVMEDIA_TYPE_AUDIO)
        #expect(sound.pointee.codec_id == AV_CODEC_ID_S302M)
        #expect(sound.pointee.ch_layout.nb_channels == 4)
        #expect(sound.pointee.sample_rate == 48_000)
    }

    private func expectQuickOpen(_ extra: SyntheticTS.ExtraStream, streamTypeAfter: AVMediaType) throws {
        let ts = SyntheticTS.broadcast(accessUnits: 3000, extra: extra)
        #expect(ts.count > 4_000_000)
        let opened = try open(ts)
        defer { opened.demuxer.close() }

        #expect(opened.reader.highWaterMark < 1_000_000)
        let video = try #require(opened.demuxer.stream(at: 0)?.pointee.codecpar)
        #expect(video.pointee.width == 64)
        let sections = try #require(opened.demuxer.stream(at: 1))
        #expect(sections.pointee.id == Int32(SyntheticTS.extraPID))
        #expect(sections.pointee.codecpar.pointee.codec_type == streamTypeAfter)
        #expect(sections.pointee.codecpar.pointee.codec_id == AV_CODEC_ID_NONE)
        #expect(sections.pointee.discard == AVDISCARD_DEFAULT)
    }

    private func open(_ ts: Data) throws -> (demuxer: Demuxer, reader: ProbeReachReader) {
        let reader = ProbeReachReader(data: ts)
        let demuxer = Demuxer()
        try demuxer.open(reader: reader, formatHint: "mpegts", profile: .playback, isLive: true)
        #expect(demuxer.videoStreamIndex == 0)
        return (demuxer, reader)
    }
}
