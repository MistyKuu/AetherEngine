import Foundation
import AetherLibavutil
import AetherLibavcodec
import AetherLibavformat

struct SectionStreamPark {
    static let sectionStreamTypes: Set<UInt32> = [0x05, 0x0A, 0x0B, 0x0C, 0x0D, 0x13, 0x14,
                                                  0x16, 0x17, 0x18, 0x19]

    private let context: UnsafeMutablePointer<AVFormatContext>
    private var examined = 0
    private var parked: [Int] = []

    /// `mpegts.c` asks for a guess by content for every `BSSD` track, in case it is AC-3 after all, and holds all
    /// packets back until 2500 packets of it or `probesize` bytes are in: half a minute of a live source. The
    /// guess reads `probesize` from the context, the analysis has its own copy, so this ends the guess alone.
    static let s302mGuessBytes: Int64 = 512 * 1024
    private var s302mStreams: [Int] = []
    private var probesizeBefore: Int64?

    init(_ context: UnsafeMutablePointer<AVFormatContext>) {
        self.context = context
    }

    static func needsNoProbe(streamType: UInt32, codecID: AVCodecID, codecType: AVMediaType) -> Bool {
        codecType == AVMEDIA_TYPE_UNKNOWN && codecID == AV_CODEC_ID_NONE && sectionStreamTypes.contains(streamType)
    }

    private mutating func boundS302MGuess() {
        guard !s302mStreams.isEmpty, probesizeBefore == nil else { return }
        probesizeBefore = context.pointee.probesize
        context.pointee.probesize = min(context.pointee.probesize, Self.s302mGuessBytes)
    }

    mutating func parkNewStreams() {
        boundS302MGuess()
        let count = Int(context.pointee.nb_streams)
        guard examined < count else { return }
        for index in examined..<count {
            guard let codecpar = context.pointee.streams[index]?.pointee.codecpar else { continue }
            if S302MAudio.assume(codecpar) {
                s302mStreams.append(index)
                continue
            }
            guard Self.needsNoProbe(streamType: codecpar.pointee.codec_tag, codecID: codecpar.pointee.codec_id,
                                    codecType: codecpar.pointee.codec_type)
            else { continue }
            codecpar.pointee.codec_type = AVMEDIA_TYPE_DATA
            parked.append(index)
        }
        examined = count
    }

    func unpark() {
        if let probesizeBefore { context.pointee.probesize = probesizeBefore }
        for index in s302mStreams where index < Int(context.pointee.nb_streams) {
            guard let codecpar = context.pointee.streams[index]?.pointee.codecpar else { continue }
            S302MAudio.forget(codecpar)
        }
        for index in parked where index < Int(context.pointee.nb_streams) {
            guard let codecpar = context.pointee.streams[index]?.pointee.codecpar,
                  codecpar.pointee.codec_type == AVMEDIA_TYPE_DATA, codecpar.pointee.codec_id == AV_CODEC_ID_NONE
            else { continue }
            codecpar.pointee.codec_type = AVMEDIA_TYPE_UNKNOWN
        }
    }
}
