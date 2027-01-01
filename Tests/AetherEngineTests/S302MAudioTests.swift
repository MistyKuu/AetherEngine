import Testing
import AetherLibavcodec
import AetherLibavutil
@testable import AetherEngine

/// The packets and the samples both come from FFmpeg's own encoder and decoder.
@Suite("S302M sound")
struct S302MAudioTests {
    private static func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map { place in
            let start = hex.index(hex.startIndex, offsetBy: place)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    private func pcm(_ hex: String, channels: Int) -> [UInt8]? {
        Self.bytes(hex).withUnsafeBufferPointer { S302MAudio.pcm(of: $0, channels: channels) }
    }

    static let sixteen = "0028000000001666408ab8045a4016ec07ac40a6d208df8068ea0835800c9a0fd2809e8a057b0053020e1600"
    static let twenty = "0030001000000166664008ab80e45a407e6ec067ac40aa6d2068df807a8ea070358020c9a06fd28089e8a0857b00b93020b61600"
    static let twentyFour = "0038002000000016666640f08ab804e45a40d7e6ec0a67ac40caa6d20868df8037a8ea0e703580a20c9a0c6fd280989e8a0f857b005b930201b61600"
    static let fourChannels = "007040200000001666664000000010000030f08ab804e45a406d66080f5abe30d7e6ec0a67ac4047ee040f5d6bb0caa6d20868df806dfbf40509edf037a8ea0e7035809bb27c06445580a20c9a0c6fd28010eed20f7a2cc0989e8a0f857b007968ea0903afc05b930201b61600bff70601777dc0"

    @Test("every sample size gives the samples FFmpeg gives", arguments: [
        (sixteen, "0000002666001d510025a200376800235e004b65001fb1005716001ac10059300014bf005179000dea0040ca00068700"),
        (twenty, "0000002666601d510025a2703767e0235e604b65501fb1605715e01ac0e059304014bf605179100dea1040c9d00686d0"),
        (twentyFour, "0000002666661d510f25a2723767eb235e654b65531fb1615715ec1ac0e759304514bf635179190dea1f40c9da0686d8"),
    ])
    func sampleSizes(packet: String, samples: String) {
        #expect(pcm(packet, channels: 2) == Self.bytes(samples))
    }

    @Test("four channels keep their order, and a decoder opened for two gets the first pair")
    func channels() {
        let four = Self.bytes("000000266666000000c000001d510f25a2721066b6c7d5af3767eb235e652077e2dd6baf4b65531fb1612fdfb6fb790a5715ec1ac0e73e4dd91aa22659304514bf634b77083345ef5179190dea1f57169e3f5c0940c9da0686d860effd3beee8")
        #expect(pcm(Self.fourChannels, channels: 4) == four)
        #expect(pcm(Self.fourChannels, channels: 2) == stride(from: 0, to: four.count, by: 12).flatMap { Array(four[$0..<$0 + 6]) })
        let widened = pcm(Self.twentyFour, channels: 4)
        #expect(widened?.count == 96)
        #expect(widened?[6..<12].allSatisfy { $0 == 0 } == true)
    }

    @Test("a cut packet, a wrong size and a header alone are refused")
    func refusals() {
        #expect(pcm(String(Self.twentyFour.dropLast(2)), channels: 2) == nil)
        #expect(pcm("00000000", channels: 2) == nil)
        #expect(pcm("", channels: 2) == nil)
        #expect(pcm("00380030" + Self.twentyFour.dropFirst(8), channels: 2) == nil)
    }

    @Test("a compressed burst is silence, not noise")
    func burst() {
        let start = "00050000" + "4e1f0f8720"
        #expect(pcm(start, channels: 2) == [UInt8](repeating: 0, count: 6))
    }

    @Test("the PCM decoder behind it gives the samples back, and the parameters come from the packet")
    func decodes() throws {
        let data = Self.bytes(Self.fourChannels)
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        let held = try #require(packet)
        #expect(av_new_packet(held, Int32(data.count)) == 0)
        held.pointee.data.update(from: data, count: data.count)
        held.pointee.pts = 90_000
        var parameters = avcodec_parameters_alloc()
        defer { avcodec_parameters_free(&parameters) }
        let par = try #require(parameters)
        par.pointee.codec_type = AVMEDIA_TYPE_AUDIO
        par.pointee.codec_id = AV_CODEC_ID_S302M
        #expect(S302MAudio.describe(par, from: held))
        #expect(par.pointee.ch_layout.nb_channels == 4)
        #expect(par.pointee.sample_rate == 48_000)
        let codec = try #require(S302MAudio.decoder(for: AV_CODEC_ID_S302M))
        var context = avcodec_alloc_context3(codec)
        defer { avcodec_free_context(&context) }
        let ctx = try #require(context)
        #expect(avcodec_parameters_to_context(ctx, par) >= 0)
        S302MAudio.prepare(ctx)
        #expect(avcodec_open2(ctx, codec, nil) == 0)
        #expect(S302MAudio.send(held, of: AV_CODEC_ID_S302M, to: ctx) == 0)
        var frame = av_frame_alloc()
        defer { av_frame_free(&frame) }
        let out = try #require(frame)
        #expect(avcodec_receive_frame(ctx, out) == 0)
        #expect(out.pointee.nb_samples == 8)
        #expect(out.pointee.pts == 90_000)
    }
}
