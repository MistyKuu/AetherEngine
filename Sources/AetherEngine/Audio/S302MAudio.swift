import AetherLibavcodec
import AetherLibavutil

/// SMPTE 302M sound in an MPEG transport stream: PCM for AES3, 2 to 8 channels of 16, 20 or 24 bits at
/// 48 kHz, every byte with its bits reversed. libavcodec's own decoder for it is not in the build, and nothing
/// more than unpacking is needed, so the packets are turned into 24-bit big-endian PCM in front of the PCM
/// decoder. The demuxer keeps the stream as it is, so a recording carries the source's own packets.
enum S302MAudio {
    static let sampleRate: Int32 = 48_000
    static let bytesPerSample = 3

    struct Header: Equatable {
        let channels: Int
        let bits: Int

        static let byteCount = 4

        /// Nil for anything whose announced size is not the size it came with.
        init?(_ packet: UnsafeBufferPointer<UInt8>) {
            guard packet.count > Self.byteCount else { return nil }
            let word = packet.prefix(Self.byteCount).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let bits = 16 + Int(word >> 4 & 3) * 4
            guard Int(word >> 16) == packet.count - Self.byteCount, bits <= 24 else { return nil }
            channels = Int(word >> 14 & 3) * 2 + 2
            self.bits = bits
        }
    }

    /// The words that begin a compressed burst (SMPTE 337: Dolby E and its kin) carried in place of PCM, at
    /// each of its three sample sizes. Played as samples such a pair is full-scale noise.
    private static let burstStarts: [Int: (UInt32, UInt32)] = [
        16: (0xF872_00, 0x4E1F_00), 20: (0x6F87_20, 0x54E1_F0), 24: (0x96F8_72, 0xA54E_1F),
    ]

    private static let reversed: [UInt8] = (0...255).map { value in
        (0..<8).reduce(UInt8(0)) { $0 << 1 | UInt8(value >> $1 & 1) }
    }

    /// The samples of one packet, interleaved for `channels` channels. A packet with fewer leaves the others
    /// silent, one with more loses them: the decoder behind it was opened for that count.
    static func pcm(of packet: UnsafeBufferPointer<UInt8>, channels: Int) -> [UInt8]? {
        guard let header = Header(packet), channels > 0 else { return nil }
        let pairBytes = header.bits / 4 + 1
        let pairsPerFrame = header.channels / 2
        let body = UnsafeBufferPointer(rebasing: packet.dropFirst(Header.byteCount))
        let frames = body.count / (pairBytes * pairsPerFrame)
        guard frames > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: frames * channels * bytesPerSample)
        var carriesBurst = false
        for frame in 0..<frames {
            for pair in 0..<pairsPerFrame where pair * 2 + 1 < channels {
                let (left, right) = samples(of: body, at: (frame * pairsPerFrame + pair) * pairBytes, bits: header.bits)
                carriesBurst = carriesBurst || startsBurst(left, right)
                let place = (frame * channels + pair * 2) * bytesPerSample
                write(left, to: &out, at: place)
                write(right, to: &out, at: place + bytesPerSample)
            }
        }
        return carriesBurst ? [UInt8](repeating: 0, count: out.count) : out
    }

    private static func startsBurst(_ left: UInt32, _ right: UInt32) -> Bool {
        burstStarts.values.contains { $0.0 == left && $0.1 == right }
    }

    private static func write(_ sample: UInt32, to out: inout [UInt8], at place: Int) {
        out[place] = UInt8(truncatingIfNeeded: sample >> 16)
        out[place + 1] = UInt8(truncatingIfNeeded: sample >> 8)
        out[place + 2] = UInt8(truncatingIfNeeded: sample)
    }

    /// One pair, both samples at the top of 24 bits.
    private static func samples(of body: UnsafeBufferPointer<UInt8>, at place: Int, bits: Int) -> (UInt32, UInt32) {
        func byte(_ index: Int, keeping mask: UInt8 = 0xFF) -> UInt32 {
            UInt32(reversed[Int(body[place + index] & mask)])
        }
        switch bits {
        case 16:
            let right = byte(4, keeping: 0xF0) << 12 | byte(3) << 4 | byte(2) >> 4
            return ((byte(1) << 8 | byte(0)) << 8, (right & 0xFFFF) << 8)
        case 20:
            return ((byte(2, keeping: 0xF0) << 16 | byte(1) << 8 | byte(0)) << 4,
                    (byte(5, keeping: 0xF0) << 16 | byte(4) << 8 | byte(3)) << 4)
        default:
            return (byte(2) << 16 | byte(1) << 8 | byte(0),
                    byte(6, keeping: 0xF0) << 20 | byte(5) << 12 | byte(4) << 4 | byte(3, keeping: 0x0F) >> 4)
        }
    }

    /// The decoder that plays `codecID`: libavcodec's own, and the PCM one for S302M.
    static func decoder(for codecID: AVCodecID) -> UnsafePointer<AVCodec>? {
        avcodec_find_decoder(codecID == AV_CODEC_ID_S302M ? AV_CODEC_ID_PCM_S24BE : codecID)
    }

    /// Call between `avcodec_parameters_to_context` and the open.
    static func prepare(_ context: UnsafeMutablePointer<AVCodecContext>) {
        guard context.pointee.codec_id == AV_CODEC_ID_S302M else { return }
        context.pointee.codec_id = AV_CODEC_ID_PCM_S24BE
        context.pointee.codec_tag = 0
        context.pointee.bits_per_coded_sample = 24
    }

    /// `avcodec_send_packet`, with the packet unpacked first when the stream is S302M.
    static func send(
        _ packet: UnsafePointer<AVPacket>, of codecID: AVCodecID, to context: UnsafeMutablePointer<AVCodecContext>
    ) -> Int32 {
        guard codecID == AV_CODEC_ID_S302M else { return avcodec_send_packet(context, packet) }
        let bytes = UnsafeBufferPointer(start: packet.pointee.data, count: max(0, Int(packet.pointee.size)))
        guard let samples = pcm(of: bytes, channels: Int(context.pointee.ch_layout.nb_channels)) else {
            return FFmpegErr.invalidData
        }
        var unpacked = av_packet_alloc()
        defer { av_packet_free(&unpacked) }
        guard let unpacked, av_new_packet(unpacked, Int32(samples.count)) >= 0,
              av_packet_copy_props(unpacked, packet) >= 0 else { return FFmpegErr.invalidData }
        samples.withUnsafeBytes { unpacked.pointee.data.update(from: $0.bindMemory(to: UInt8.self).baseAddress!, count: samples.count) }
        return avcodec_send_packet(context, unpacked)
    }

    /// Without a decoder for S302M the stream analysis waits for its rate and channels until its budget ends, on
    /// a live source at the speed of the line. So the track gets a rate and a layout for as long as it runs. Its
    /// type cannot carry that, as with AC-4: `mpegts.c` sets it again with every table of a `BSSD` track.
    static func assume(_ codecpar: UnsafeMutablePointer<AVCodecParameters>) -> Bool {
        guard codecpar.pointee.codec_id == AV_CODEC_ID_S302M, codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO,
              codecpar.pointee.ch_layout.nb_channels == 0 else { return false }
        codecpar.pointee.sample_rate = sampleRate
        av_channel_layout_default(&codecpar.pointee.ch_layout, 2)
        return true
    }

    static func forget(_ codecpar: UnsafeMutablePointer<AVCodecParameters>) {
        guard codecpar.pointee.codec_id == AV_CODEC_ID_S302M else { return }
        codecpar.pointee.sample_rate = 0
        av_channel_layout_uninit(&codecpar.pointee.ch_layout)
    }

    /// What the container does not say and the first packet does.
    static func describe(_ codecpar: UnsafeMutablePointer<AVCodecParameters>, from packet: UnsafePointer<AVPacket>) -> Bool {
        let bytes = UnsafeBufferPointer(start: packet.pointee.data, count: max(0, Int(packet.pointee.size)))
        guard let header = Header(bytes) else { return false }
        codecpar.pointee.sample_rate = sampleRate
        codecpar.pointee.format = AV_SAMPLE_FMT_S32.rawValue
        codecpar.pointee.bits_per_raw_sample = Int32(header.bits)
        av_channel_layout_uninit(&codecpar.pointee.ch_layout)
        av_channel_layout_default(&codecpar.pointee.ch_layout, Int32(header.channels))
        return true
    }
}
