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

    init(_ context: UnsafeMutablePointer<AVFormatContext>) {
        self.context = context
    }

    static func needsNoProbe(streamType: UInt32, codecID: AVCodecID, codecType: AVMediaType) -> Bool {
        codecType == AVMEDIA_TYPE_UNKNOWN && codecID == AV_CODEC_ID_NONE && sectionStreamTypes.contains(streamType)
    }

    mutating func parkNewStreams() {
        let count = Int(context.pointee.nb_streams)
        guard examined < count else { return }
        for index in examined..<count {
            guard let codecpar = context.pointee.streams[index]?.pointee.codecpar,
                  Self.needsNoProbe(streamType: codecpar.pointee.codec_tag, codecID: codecpar.pointee.codec_id,
                                    codecType: codecpar.pointee.codec_type)
            else { continue }
            codecpar.pointee.codec_type = AVMEDIA_TYPE_DATA
            parked.append(index)
        }
        examined = count
    }

    func unpark() {
        for index in parked where index < Int(context.pointee.nb_streams) {
            guard let codecpar = context.pointee.streams[index]?.pointee.codecpar,
                  codecpar.pointee.codec_type == AVMEDIA_TYPE_DATA, codecpar.pointee.codec_id == AV_CODEC_ID_NONE
            else { continue }
            codecpar.pointee.codec_type = AVMEDIA_TYPE_UNKNOWN
        }
    }
}
