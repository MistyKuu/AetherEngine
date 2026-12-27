import Foundation
import AetherLibavcodec
import AetherLibavutil

/// What a live MPEG-TS source can change on the stream it already sends, and what the muxer's init has to
/// say about it. A channel made of files changes both at a file boundary.
enum LiveFormatChange {

    /// The AudioSpecificConfig an ADTS header describes: object type, sampling index, channel configuration.
    /// nil for bytes that are not an ADTS frame, a reserved rate, or a layout kept in a PCE.
    static func audioSpecificConfig(adts frame: UnsafeRawBufferPointer) -> [UInt8]? {
        guard frame.count >= 7, frame[0] == 0xFF, frame[1] & 0xF6 == 0xF0 else { return nil }
        let objectType = Int(frame[2] >> 6) + 1
        let samplingIndex = Int((frame[2] >> 2) & 0x0F)
        let channels = Int(((frame[2] & 0x01) << 2) | (frame[3] >> 6))
        guard samplingIndex < sampleRates.count, channels > 0 else { return nil }
        return [UInt8((objectType << 3) | (samplingIndex >> 1)),
                UInt8(((samplingIndex & 1) << 7) | (channels << 3))]
    }

    static let sampleRates: [Int32] = [96000, 88200, 64000, 48000, 44100, 32000,
                                       24000, 22050, 16000, 12000, 11025, 8000, 7350]

    /// The rate and channel count a two-byte AudioSpecificConfig states.
    static func format(ofConfig asc: [UInt8]) -> (sampleRate: Int32, channels: Int32)? {
        guard asc.count >= 2 else { return nil }
        let samplingIndex = Int(((asc[0] & 0x07) << 1) | (asc[1] >> 7))
        let configuration = Int32((asc[1] >> 3) & 0x0F)
        guard samplingIndex < sampleRates.count, (1...7).contains(configuration) else { return nil }
        return (sampleRates[samplingIndex], configuration == 7 ? 8 : configuration)
    }

    /// `current` with the format of `asc`, for the muxer's next init.
    static func codecParameters(_ current: UnsafePointer<AVCodecParameters>, with asc: [UInt8])
        -> HLSVideoEngine.OwnedCodecParameters? {
        guard let format = format(ofConfig: asc), let next = HLSVideoEngine.OwnedCodecParameters(copying: current),
              setExtradata(next.ptr, asc) else { return nil }
        next.ptr.pointee.sample_rate = format.sampleRate
        next.ptr.pointee.profile = Int32(asc[0] >> 3) - 1
        av_channel_layout_uninit(&next.ptr.pointee.ch_layout)
        av_channel_layout_default(&next.ptr.pointee.ch_layout, format.channels)
        return next
    }

    /// Parameter sets sit in front of the slices, so the head of a keyframe is enough.
    private static let parameterSetScanBytes = 64 * 1024

    /// The VPS, SPS and PPS at the head of an Annex-B HEVC keyframe, still in Annex B. nil when one is missing.
    static func hevcParameterSets(annexB data: UnsafeBufferPointer<UInt8>) -> [UInt8]? {
        let head = Array(data.prefix(parameterSetScanBytes))
        var sets: [Int: [UInt8]] = [:]
        for nal in VideoConfigRecord.splitAnnexBNALs(head) {
            guard let first = nal.first else { continue }
            let type = Int(first >> 1) & 0x3F
            if type < 32 { break }
            if (32...34).contains(type), sets[type] == nil { sets[type] = nal }
        }
        guard let vps = sets[32], let sps = sets[33], let pps = sets[34] else { return nil }
        return [vps, sps, pps].flatMap { [0, 0, 0, 1] + $0 }
    }

    /// The picture size HEVC parameter sets describe, as the decoder reads them.
    static func hevcDimensions(parameterSets: [UInt8]) -> (width: Int32, height: Int32)? {
        guard let codec = avcodec_find_decoder(AV_CODEC_ID_HEVC) else { return nil }
        var context = avcodec_alloc_context3(codec)
        defer { avcodec_free_context(&context) }
        guard let context, let bytes = paddedCopy(parameterSets) else { return nil }
        context.pointee.extradata = bytes
        context.pointee.extradata_size = Int32(parameterSets.count)
        context.pointee.thread_count = 1
        guard avcodec_open2(context, codec, nil) >= 0, context.pointee.width > 0, context.pointee.height > 0 else { return nil }
        return (context.pointee.width, context.pointee.height)
    }

    static func setExtradata(_ par: UnsafeMutablePointer<AVCodecParameters>, _ bytes: [UInt8]) -> Bool {
        guard let copy = paddedCopy(bytes) else { return false }
        av_freep(&par.pointee.extradata)
        par.pointee.extradata = copy
        par.pointee.extradata_size = Int32(bytes.count)
        return true
    }

    private static func paddedCopy(_ bytes: [UInt8]) -> UnsafeMutablePointer<UInt8>? {
        let padding = Int(AV_INPUT_BUFFER_PADDING_SIZE)
        guard let copy = av_malloc(bytes.count + padding)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        bytes.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { memcpy(copy, base, bytes.count) }
        }
        memset(copy + bytes.count, 0, padding)
        return copy
    }
}

/// A sound format that has to repeat before the track follows it: one damaged header is not a change.
struct AACFormatGate {
    static let framesToConfirm = 3
    private var candidate: [UInt8]?
    private var frames = 0

    mutating func confirms(_ incoming: [UInt8], from current: [UInt8]) -> Bool {
        guard incoming != current else {
            candidate = nil
            frames = 0
            return false
        }
        frames = incoming == candidate ? frames + 1 : 1
        candidate = incoming
        return frames >= Self.framesToConfirm
    }
}
