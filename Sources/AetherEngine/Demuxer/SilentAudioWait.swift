import Foundation
import AetherLibavutil
import AetherLibavcodec
import AetherLibavformat

enum LiveAudioReport: Sendable, Equatable {
    case silent(Set<Int32>)
    case spoke(Int32)
}

struct SilentAudioWatch: Sendable {
    struct Spoken: Equatable, Sendable {
        let wasDiscarded: Bool
    }

    private(set) var silent: Set<Int32> = []
    private var discarded: Set<Int32> = []

    init(silent: Set<Int32> = []) {
        self.silent = silent
    }

    mutating func keepForFirstPacket(_ index: Int32) -> Bool {
        guard silent.contains(index) else { return false }
        discarded.insert(index)
        return true
    }

    mutating func takeFirstPacket(of index: Int32) -> Spoken? {
        guard silent.remove(index) != nil else { return nil }
        return Spoken(wasDiscarded: discarded.remove(index) != nil)
    }
}

struct SilentAudioWait {
    static let secondsBesideASpeakingTrack = 1.5
    static let secondsForTheOnlyTrack = 3.0
    static let latmStreamType: UInt32 = 0x11

    enum Track: Equatable, Sendable {
        case picture(shown: Bool)
        case sound(speaks: Bool)
        case unnamed
        case other
    }

    private let context: UnsafeMutablePointer<AVFormatContext>
    private var picturesFrom: Int64?
    private(set) var ended = false

    init(_ context: UnsafeMutablePointer<AVFormatContext>) {
        self.context = context
    }

    static func ends(tracks: [Track], secondsOfPicture: Double) -> Bool {
        guard tracks.contains(.sound(speaks: false)), tracks.contains(.picture(shown: true)),
              !tracks.contains(.picture(shown: false)), !tracks.contains(.unnamed) else { return false }
        let limit = tracks.contains(.sound(speaks: true)) ? secondsBesideASpeakingTrack : secondsForTheOnlyTrack
        return secondsOfPicture >= limit
    }

    static func isAnnouncedLATM(streamType: UInt32, codecID: AVCodecID, codecType: AVMediaType) -> Bool {
        codecType == AVMEDIA_TYPE_UNKNOWN && codecID == AV_CODEC_ID_NONE && streamType == latmStreamType
    }

    private static func isAnnouncedLATM(_ codecpar: UnsafeMutablePointer<AVCodecParameters>) -> Bool {
        isAnnouncedLATM(streamType: codecpar.pointee.codec_tag, codecID: codecpar.pointee.codec_id,
                        codecType: codecpar.pointee.codec_type)
    }

    static func nameAnnouncedLATM(in context: UnsafeMutablePointer<AVFormatContext>) {
        for index in 0..<Int(context.pointee.nb_streams) {
            guard let codecpar = context.pointee.streams[index]?.pointee.codecpar, isAnnouncedLATM(codecpar) else { continue }
            codecpar.pointee.codec_type = AVMEDIA_TYPE_AUDIO
            codecpar.pointee.codec_id = AV_CODEC_ID_AAC_LATM
        }
    }

    static func silentStreams(in context: UnsafeMutablePointer<AVFormatContext>) -> Set<Int32> {
        Set((0..<Int32(context.pointee.nb_streams)).filter { index in
            context.pointee.streams[Int(index)].map(isSilentAfterAnalysis) ?? false
        })
    }

    private static func isSilentAfterAnalysis(_ stream: UnsafeMutablePointer<AVStream>) -> Bool {
        guard stream.pointee.discard != AVDISCARD_ALL, let codecpar = stream.pointee.codecpar else { return false }
        return codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO && codecpar.pointee.sample_rate <= 0
    }

    mutating func isDue() -> Bool {
        guard !ended, (context.pointee.ctx_flags & AVFMTCTX_NOHEADER) == 0 else { return false }
        let streams = (0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
        let tracks = streams.map { Self.track(of: $0) }
        guard tracks.contains(.sound(speaks: false)),
              let place = tracks.firstIndex(of: .picture(shown: true)) else { return false }
        ended = Self.ends(tracks: tracks, secondsOfPicture: secondsOfPicture(streams[place]))
        return ended
    }

    private mutating func secondsOfPicture(_ stream: UnsafeMutablePointer<AVStream>) -> Double {
        guard let parser = av_stream_get_parser(stream), parser.pointee.last_dts != Int64.min else { return 0 }
        let now = parser.pointee.last_dts
        guard let from = picturesFrom, now >= from else {
            picturesFrom = now
            return 0
        }
        let timeBase = stream.pointee.time_base
        guard timeBase.num > 0, timeBase.den > 0 else { return 0 }
        return Double(now &- from) * Double(timeBase.num) / Double(timeBase.den)
    }

    private static func track(of stream: UnsafeMutablePointer<AVStream>) -> Track {
        guard stream.pointee.discard != AVDISCARD_ALL, let codecpar = stream.pointee.codecpar else { return .other }
        switch codecpar.pointee.codec_type {
        case AVMEDIA_TYPE_VIDEO:
            let parsed = av_stream_get_parser(stream).map { $0.pointee.width > 0 } ?? false
            return .picture(shown: parsed || codecpar.pointee.width > 0)
        case AVMEDIA_TYPE_AUDIO:
            return .sound(speaks: stream.pointee.start_time != Int64.min)
        case AVMEDIA_TYPE_UNKNOWN:
            return isAnnouncedLATM(codecpar) ? .sound(speaks: false) : .unnamed
        default:
            return .other
        }
    }
}
