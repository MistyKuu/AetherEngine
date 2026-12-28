import Testing
import Foundation
import os
import AetherLibavutil
import AetherLibavcodec
import AetherLibavformat
@testable import AetherEngine

@Suite("A sound track that is announced but sends nothing does not hold the first picture", .timeLimit(.minutes(5)))
struct LiveSilentAudioTests {

    private static let spoken = SyntheticTS.Sound(pid: 0x0111, language: "eng", speaksFrom: 0)
    private static let picturesPerSecond = 25
    private static let packetsPerPicture = 2

    private static func late(_ seconds: Int?, format: SyntheticTS.Sound.Format = .mpeg) -> SyntheticTS.Sound {
        .init(pid: 0x0112, language: "pol", speaksFrom: seconds.map { $0 * picturesPerSecond }, format: format)
    }

    @Test("the wait ends at 1.5 s beside a track that speaks and at 3 s without one")
    func limits() {
        let beside: [SilentAudioWait.Track] = [.picture(shown: true), .sound(speaks: true), .sound(speaks: false)]
        #expect(!SilentAudioWait.ends(tracks: beside, secondsOfPicture: 1.49))
        #expect(SilentAudioWait.ends(tracks: beside, secondsOfPicture: 1.5))
        let only: [SilentAudioWait.Track] = [.picture(shown: true), .sound(speaks: false), .other]
        #expect(!SilentAudioWait.ends(tracks: only, secondsOfPicture: 2.99))
        #expect(SilentAudioWait.ends(tracks: only, secondsOfPicture: 3.0))
    }

    @Test("the wait goes on for a picture that has not come, a stream without a name, or sound that all speaks")
    func whatKeepsTheAnalysisGoing() {
        #expect(!SilentAudioWait.ends(tracks: [.picture(shown: false), .sound(speaks: false)], secondsOfPicture: 60))
        #expect(!SilentAudioWait.ends(tracks: [.sound(speaks: false)], secondsOfPicture: 60))
        #expect(!SilentAudioWait.ends(tracks: [.picture(shown: true), .sound(speaks: false), .unnamed], secondsOfPicture: 60))
        #expect(!SilentAudioWait.ends(tracks: [.picture(shown: true), .sound(speaks: true)], secondsOfPicture: 60))
    }

    @Test("a track silent from the start stays in the list while the other one plays")
    func silentFromTheStart() throws {
        let opened = try open([Self.spoken, Self.late(nil)])
        defer { opened.demuxer.close() }
        #expect(opened.reader.highWaterMark < 1_000_000)
        #expect(opened.demuxer.audioTrackInfos().count == 2)
        #expect(opened.demuxer.silentAudioStreams == [2])
        #expect(opened.demuxer.audioStreamIndex == 1)
        #expect(opened.reports.all == [.silent([2])])
        try read(opened.demuxer, pictures: 500)
        #expect(opened.reports.all == [.silent([2])])
    }

    @Test("a track that starts 5 s or a minute later is reported once, whether the session reads it or not",
          arguments: [5, 60], [false, true])
    func speaksLater(seconds: Int, isRead: Bool) throws {
        let opened = try open([Self.spoken, Self.late(seconds)])
        defer { opened.demuxer.close() }
        #expect(opened.demuxer.silentAudioStreams == [2])
        opened.demuxer.discardAllStreamsExcept(isRead ? [0, 1, 2] : [0, 1])
        let seen = try read(opened.demuxer, pictures: (seconds + 4) * Self.picturesPerSecond)
        #expect(opened.reports.all == [.silent([2]), .spoke(2)])
        #expect(opened.demuxer.silentAudioStreams.isEmpty)
        #expect(seen.contains(2) == isRead)
        let discard = try #require(opened.demuxer.stream(at: 2)?.pointee.discard)
        #expect(discard == (isRead ? AVDISCARD_DEFAULT : AVDISCARD_ALL))
    }

    @Test("the only sound track is late: the picture opens and the track is reported when it speaks")
    func onlyTrackLate() throws {
        let opened = try open([Self.late(12)])
        defer { opened.demuxer.close() }
        #expect(opened.reader.highWaterMark < 1_000_000)
        #expect(opened.demuxer.audioTrackInfos().count == 1)
        #expect(opened.demuxer.silentAudioStreams == [1])
        opened.demuxer.discardAllStreamsExcept([0])
        try read(opened.demuxer, pictures: 16 * Self.picturesPerSecond)
        #expect(opened.reports.all == [.silent([1]), .spoke(1)])
    }

    @Test("a LATM track that says nothing is a silent sound track, not a stream without a name",
          arguments: [SyntheticTS.Sound.Format.mpeg, .latm])
    func silentLATM(spokenFormat: SyntheticTS.Sound.Format) throws {
        var spoken = Self.spoken
        spoken.format = spokenFormat
        let opened = try open([spoken, Self.late(nil, format: .latm)])
        defer { opened.demuxer.close() }
        #expect(opened.reader.highWaterMark < 1_000_000)
        #expect(opened.demuxer.audioTrackInfos().map(\.codec) == [spokenFormat == .latm ? "aac_latm" : "mp2", "aac_latm"])
        #expect(opened.demuxer.audioStreamIndex == 1)
        #expect(opened.reports.all == [.silent([2])])
    }

    @Test("a LATM track that starts 5 s later is reported when it speaks, beside another track and as the only one",
          arguments: [true, false])
    func latmSpeaksLater(beside: Bool) throws {
        let late = Self.late(5, format: .latm)
        let opened = try open(beside ? [Self.spoken, late] : [late])
        defer { opened.demuxer.close() }
        let index: Int32 = beside ? 2 : 1
        #expect(opened.reader.highWaterMark < 1_000_000)
        #expect(opened.demuxer.silentAudioStreams == [index])
        opened.demuxer.discardAllStreamsExcept(Set(0...index))
        let seen = try read(opened.demuxer, pictures: 9 * Self.picturesPerSecond)
        #expect(opened.reports.all == [.silent([index]), .spoke(index)])
        #expect(seen.contains(index))
    }

    @Test("a LATM track that speaks from the start is not silent")
    func latmSpeaksAtOnce() throws {
        let opened = try open([Self.spoken, Self.late(0, format: .latm)])
        defer { opened.demuxer.close() }
        #expect(opened.demuxer.audioTrackInfos().map(\.codec) == ["mp2", "aac_latm"])
        #expect(opened.reports.all == [.silent([])])
    }

    @Test("only a stream of the LATM type without a codec counts as announced LATM")
    func announcedLATM() {
        #expect(SilentAudioWait.isAnnouncedLATM(streamType: 0x11, codecID: AV_CODEC_ID_NONE, codecType: AVMEDIA_TYPE_UNKNOWN))
        #expect(!SilentAudioWait.isAnnouncedLATM(streamType: 0x10, codecID: AV_CODEC_ID_NONE, codecType: AVMEDIA_TYPE_UNKNOWN))
        #expect(!SilentAudioWait.isAnnouncedLATM(streamType: 0x11, codecID: AV_CODEC_ID_AAC_LATM, codecType: AVMEDIA_TYPE_UNKNOWN))
        #expect(!SilentAudioWait.isAnnouncedLATM(streamType: 0x11, codecID: AV_CODEC_ID_NONE, codecType: AVMEDIA_TYPE_DATA))
    }

    /// FFmpegBuild 4.4.0 reads the DSM-CC types as sections, so the packets of such a track never arrive.
    @Test("AC-3 announced under a type of sections holds nothing")
    func ac3UnderSectionTypeSpeaksAtOnce() throws {
        let opened = try open([Self.spoken, .init(pid: 0x0112, language: "pol", speaksFrom: 0, format: .ac3UnderSectionType)])
        defer { opened.demuxer.close() }
        #expect(opened.demuxer.audioTrackInfos().map(\.codec) == ["mp2", "ac3"])
        #expect(opened.reader.highWaterMark < 1_000_000)
        #expect(opened.reports.all == [.silent([])])
    }

    @Test("AC-3 that has only a type of sections is known by its content when it speaks from the start")
    func unnamedAC3UnderSectionTypeSpeaksAtOnce() throws {
        let opened = try open([Self.spoken, .init(pid: 0x0112, language: "pol", speaksFrom: 0,
                                                  format: .unnamedAC3UnderSectionType)])
        defer { opened.demuxer.close() }
        #expect(opened.demuxer.audioTrackInfos().map(\.codec) == ["mp2", "ac3"])
        #expect(opened.reports.all == [.silent([])])
    }

    @Test("AC-3 under a type of sections that starts later holds nothing and stays out of the list",
          arguments: [SyntheticTS.Sound.Format.ac3UnderSectionType, .unnamedAC3UnderSectionType])
    func ac3UnderSectionTypeSpeaksLater(format: SyntheticTS.Sound.Format) throws {
        let opened = try open([Self.spoken, .init(pid: 0x0112, language: "pol", speaksFrom: 5 * Self.picturesPerSecond,
                                                  format: format)])
        defer { opened.demuxer.close() }
        #expect(opened.reader.highWaterMark < 1_000_000)
        #expect(opened.demuxer.audioTrackInfos().map(\.codec) == ["mp2"])
        opened.demuxer.discardAllStreamsExcept([0, 1])
        try read(opened.demuxer, pictures: 9 * Self.picturesPerSecond)
        #expect(opened.reports.all == [.silent([])])
    }

    @Test("a channel whose tracks all speak reports nothing silent")
    func everythingSpeaks() throws {
        let opened = try open([Self.spoken, Self.late(0)])
        defer { opened.demuxer.close() }
        #expect(opened.reports.all == [.silent([])])
    }

    @Test("a film whose second track starts late is analysed as before")
    func filmIsUntouched() throws {
        let opened = try open([Self.spoken, Self.late(20)], isLive: false)
        defer { opened.demuxer.close() }
        #expect(opened.reports.all.isEmpty)
        #expect(opened.demuxer.silentAudioStreams.isEmpty)
        #expect(opened.reader.highWaterMark > 1_000_000)
    }

    @Test("an open that nobody follows is analysed as before")
    func openWithoutAFollower() throws {
        let reader = ProbeReachReader(data: SyntheticTS.broadcast(accessUnits: 3000, sounds: [Self.spoken, Self.late(nil)]))
        let demuxer = Demuxer()
        try demuxer.open(reader: reader, formatHint: "mpegts", profile: .playback, isLive: true)
        defer { demuxer.close() }
        #expect(demuxer.silentAudioStreams.isEmpty)
        #expect(reader.highWaterMark > 1_000_000)
    }

    @Test("a channel read through a custom source keeps waiting: its only track starts 5 s later and plays")
    @MainActor
    func customSourceWaitsForItsSound() async throws {
        let engine = try AetherEngine()
        defer { engine.stop() }
        #expect(engine.liveAudioReporter(isLive: true) != nil)
        #expect(engine.liveAudioReporter(isLive: false) == nil)
        let reader = ProbeReachReader(data: SyntheticTS.broadcast(accessUnits: 3000, sounds: [Self.late(5)]))
        var options = LoadOptions()
        options.isLive = true
        options.preferredDecodePath = .software
        options.suppressDisplayCriteria = true
        _ = try await engine.load(source: .custom(reader, formatHint: "mpegts"), options: options)
        engine.pause()
        #expect(engine.liveAudioReporter(isLive: true) == nil)
        #expect(engine.audioTracks.map(\.id) == [1])
        #expect(engine.activeAudioTrackIndex == 1)
    }

    @Test("what plays in place of a silent track")
    func standIn() {
        #expect(LiveAudioWish.playable(wanted: 1, silent: [2], bestStream: 1, tracks: [1, 2]) == 1)
        #expect(LiveAudioWish.playable(wanted: 2, silent: [2], bestStream: 1, tracks: [1, 2]) == 1)
        #expect(LiveAudioWish.playable(wanted: 2, silent: [2], bestStream: -1, tracks: [1, 2]) == 1)
        #expect(LiveAudioWish.playable(wanted: 1, silent: [1], bestStream: -1, tracks: [1]) == -1)
        #expect(LiveAudioWish.playable(wanted: -1, silent: [], bestStream: -1, tracks: []) == -1)
    }

    @Test("the chosen language is the silent one: it is taken when it speaks")
    func chosenLanguageIsSilent() {
        var wish = LiveAudioWish()
        wish.loaded(silent: [2], chosen: 2, asked: true, keepsWish: false)
        #expect(wish.awaited == 2)
        let answer1 = wish.switchesTo(spoken: 2, nothingPlays: false)
        #expect(answer1)
        #expect(wish.awaited == nil)
        let answer2 = wish.picked(2)
        #expect(!answer2)
    }

    @Test("the only track is silent: it is taken when it speaks though nothing could be chosen")
    func onlyTrackIsTaken() {
        var wish = LiveAudioWish()
        wish.loaded(silent: [1], chosen: -1, asked: true, keepsWish: false)
        let answer3 = wish.switchesTo(spoken: 1, nothingPlays: true)
        #expect(answer3)
    }

    @Test("a silent track nobody wants changes nothing when it speaks")
    func unwantedTrack() {
        var wish = LiveAudioWish()
        wish.loaded(silent: [2], chosen: 1, asked: true, keepsWish: false)
        let answer4 = wish.switchesTo(spoken: 2, nothingPlays: false)
        #expect(!answer4)
        let answer5 = wish.picked(2)
        #expect(!answer5)
    }

    @Test("a pick of a silent track waits, and a later pick of a speaking one takes the wish back")
    func pickAndChangeOfMind() {
        var wish = LiveAudioWish()
        wish.loaded(silent: [2], chosen: 1, asked: true, keepsWish: false)
        let answer6 = wish.picked(2)
        #expect(answer6)
        let answer7 = wish.picked(1)
        #expect(!answer7)
        let answer8 = wish.switchesTo(spoken: 2, nothingPlays: false)
        #expect(!answer8)
    }

    @Test("a rebuild that plays the stand-in keeps the wish")
    func rebuildKeepsTheWish() {
        var wish = LiveAudioWish()
        wish.loaded(silent: [2], chosen: 2, asked: true, keepsWish: false)
        wish.loaded(silent: [2], chosen: 1, asked: true, keepsWish: true)
        #expect(wish.awaited == 2)
        wish.opened(silent: [])
        #expect(wish.awaited == nil)
    }

    @Test("a track that keeps falling silent is followed three times, not for ever")
    func switchesAreBounded() {
        var wish = LiveAudioWish()
        wish.loaded(silent: [2], chosen: 2, asked: true, keepsWish: false)
        for _ in 0..<3 {
            let answer9 = wish.switchesTo(spoken: 2, nothingPlays: false)
            #expect(answer9)
            wish.opened(silent: [2])
        }
        let answer10 = wish.switchesTo(spoken: 2, nothingPlays: false)
        #expect(!answer10)
    }

    private static func track(_ id: Int, describes: Bool = false, comments: Bool = false) -> TrackInfo {
        TrackInfo(id: id, name: "", codec: "aac_latm", language: nil, isDefault: false, isCommentary: comments,
                  isVisualImpaired: describes)
    }

    private static func wish(_ tracks: [TrackInfo], chosen: Int32 = -1) -> LiveAudioWish {
        var wish = LiveAudioWish()
        let silent = Set(tracks.map { Int32($0.id) })
        _ = wish.marked(tracks, silent: silent)
        wish.loaded(silent: silent, chosen: chosen, asked: true, keepsWish: false)
        return wish
    }

    @Test("nothing plays: the first track that speaks is taken, whichever it is, and the next one changes nothing",
          arguments: [(1, 2), (2, 1)] as [(Int32, Int32)])
    func firstToSpeakIsTaken(first: Int32, second: Int32) {
        var wish = Self.wish([Self.track(1), Self.track(2)])
        let takesFirst = wish.switchesTo(spoken: first, nothingPlays: true)
        #expect(takesFirst)
        let takesSecondAtOnce = wish.switchesTo(spoken: second, nothingPlays: true)
        #expect(!takesSecondAtOnce)
    }

    @Test("nothing plays and the wanted track is silent: another one stands in until the wanted one speaks")
    func standsInUntilTheWantedSpeaks() {
        var wish = Self.wish([Self.track(1), Self.track(2)])
        let waits = wish.picked(1)
        #expect(waits)
        let standsIn = wish.switchesTo(spoken: 2, nothingPlays: true)
        #expect(standsIn)
        #expect(wish.awaited == 1)
        let comesBack = wish.switchesTo(spoken: 1, nothingPlays: false)
        #expect(comesBack)
    }

    @Test("a description or a commentary that spoke first gives way to the ordinary track", arguments: [true, false])
    func asideGivesWay(describes: Bool) {
        var wish = Self.wish([Self.track(1), Self.track(2, describes: describes, comments: !describes)])
        let standsIn = wish.switchesTo(spoken: 2, nothingPlays: true)
        #expect(standsIn)
        wish.loaded(silent: [1], chosen: 2, asked: true, keepsWish: true)
        let givesWay = wish.switchesTo(spoken: 1, nothingPlays: false)
        #expect(givesWay)
        #expect(wish.standIn == nil)
    }

    @Test("the ordinary track that spoke first stays when the description speaks")
    func ordinaryStays() {
        var wish = Self.wish([Self.track(1), Self.track(2, describes: true)])
        let takesOrdinary = wish.switchesTo(spoken: 1, nothingPlays: true)
        #expect(takesOrdinary)
        let leaves = wish.switchesTo(spoken: 2, nothingPlays: false)
        #expect(!leaves)
    }

    @Test("a description the viewer picked stays when the ordinary track speaks")
    func pickedAsideStays() {
        var wish = Self.wish([Self.track(1), Self.track(2, describes: true)])
        let standsIn = wish.switchesTo(spoken: 2, nothingPlays: true)
        #expect(standsIn)
        let waits = wish.picked(2)
        #expect(!waits)
        let leaves = wish.switchesTo(spoken: 1, nothingPlays: false)
        #expect(!leaves)
    }

    @Test("a stand-in whose track fell silent again does not keep the sound from the next one")
    func silentStandInIsReplaced() {
        var wish = Self.wish([Self.track(1), Self.track(2)])
        let first = wish.switchesTo(spoken: 1, nothingPlays: true)
        #expect(first)
        wish.opened(silent: [1, 2])
        let next = wish.switchesTo(spoken: 2, nothingPlays: true)
        #expect(next)
    }

    @Test("nothing plays and the picked track is on its way: another one that speaks meanwhile does not take its place",
          arguments: [true, false])
    func pickOnItsWayIsNotReplaced(picked: Bool) {
        var wish = Self.wish([Self.track(1), Self.track(2), Self.track(3)], chosen: picked ? -1 : 1)
        if picked {
            let waits = wish.picked(1)
            #expect(waits)
        }
        let takesPicked = wish.switchesTo(spoken: 1, nothingPlays: true)
        #expect(takesPicked)
        for other in [2, 3] as [Int32] {
            let replaces = wish.switchesTo(spoken: other, nothingPlays: true)
            #expect(!replaces)
        }
        #expect(wish.wanted == 1)
        #expect(wish.standIn == nil)
    }

    @Test("a description that speaks from the start gives way when nobody asked for it",
          arguments: [(true, false), (false, false), (true, true)])
    func startingAsideGivesWay(describes: Bool, asked: Bool) {
        let tracks = [Self.track(1), Self.track(2, describes: describes, comments: !describes)]
        var wish = LiveAudioWish()
        _ = wish.marked(tracks, silent: [1])
        wish.loaded(silent: [1], chosen: 2, asked: asked, keepsWish: false)
        let givesWay = wish.switchesTo(spoken: 1, nothingPlays: false)
        #expect(givesWay == !asked)
    }

    @Test("an ordinary track that speaks from the start stays, asked for or not", arguments: [true, false])
    func startingOrdinaryStays(asked: Bool) {
        var wish = LiveAudioWish()
        _ = wish.marked([Self.track(1), Self.track(2)], silent: [1])
        wish.loaded(silent: [1], chosen: 2, asked: asked, keepsWish: false)
        let leaves = wish.switchesTo(spoken: 1, nothingPlays: false)
        #expect(!leaves)
    }

    @Test("a track silent at the start is marked, and stays marked when the session is rebuilt")
    func startsSilentIsKept() {
        var wish = LiveAudioWish()
        let tracks = [Self.track(1), Self.track(2, describes: true)]
        #expect(wish.marked(tracks, silent: [2]).map(\.startsSilent) == [false, true])
        #expect(wish.marked(tracks, silent: []).map(\.startsSilent) == [false, true])
        wish = LiveAudioWish()
        #expect(wish.marked(tracks, silent: []).map(\.startsSilent) == [false, false])
    }

    private final class Reports: Sendable {
        private let received = OSAllocatedUnfairLock(initialState: [LiveAudioReport]())
        var all: [LiveAudioReport] { received.withLock { $0 } }
        func add(_ report: LiveAudioReport) { received.withLock { $0.append(report) } }
    }

    private func open(_ sounds: [SyntheticTS.Sound], isLive: Bool = true) throws
        -> (demuxer: Demuxer, reader: ProbeReachReader, reports: Reports) {
        let ts = SyntheticTS.broadcast(accessUnits: 3000, sounds: sounds)
        #expect(ts.count > 4_000_000)
        let reader = ProbeReachReader(data: ts)
        let reports = Reports()
        let demuxer = Demuxer()
        try demuxer.open(reader: reader, formatHint: "mpegts",
                         profile: DemuxerOpenProfile.playback.withLiveAudioReport { reports.add($0) }, isLive: isLive)
        #expect(demuxer.videoStreamIndex == 0)
        return (demuxer, reader, reports)
    }

    @discardableResult
    private func read(_ demuxer: Demuxer, pictures: Int) throws -> Set<Int32> {
        var seen: Set<Int32> = []
        var left = pictures * Self.packetsPerPicture
        while left > 0, let packet = try demuxer.readPacket() {
            var owned: UnsafeMutablePointer<AVPacket>? = packet
            seen.insert(packet.pointee.stream_index)
            if packet.pointee.stream_index == 0 { left -= 1 }
            trackedPacketFree(&owned)
        }
        #expect(left == 0, "the reader ended \(left) packets early")
        return seen
    }
}
