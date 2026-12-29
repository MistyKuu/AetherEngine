import Foundation
import AetherLibavcodec
import AetherLibavutil

/// The quarter turn the source video declares in its display matrix: `AetherEngine.sourceVideoTurn`.
enum VideoTurnSignal {
    static let toleranceDegrees = 1.0

    /// AVPlayer turns a picture by the matrix of an fMP4 init in HLS on macOS. On iOS it reports the turned size and
    /// shows the coded picture stretched to it, also for a stream any other packager made, while it turns the same
    /// film as a plain file. The loopback route is HLS, so a turned film takes the software host there, which turns
    /// every frame (`PictureTurner`).
    ///
    /// A receiver on the wireless route only ever gets the native one, and a picture on its side is more there than
    /// none. The same goes for Dolby Vision that the software host cannot show.
    ///
    /// nil when the turn has no say in the route. The receiver's answer is kept for a film that loads here and is
    /// sent to a receiver later, or comes back from one (`recheckInterlaceRouteForAirPlayReceiver`).
    static func route(
        turn: Int?, isDoneByAVPlayerInHLS: Bool, receiverShowsVideo: Bool, cannotBeDrawn: Bool
    ) -> (drawnByEngine: Bool, receiverAtLoad: Bool)? {
        guard turn != nil, !isDoneByAVPlayerInHLS, !cannotBeDrawn else { return nil }
        return (!receiverShowsVideo, receiverShowsVideo)
    }

    nonisolated(unsafe) static var isDoneByAVPlayerInHLS: Bool = {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }()

    /// Clockwise degrees (90, 180 or 270) a player has to turn the coded picture by, nil for an upright
    /// picture, a mirrored one, any other angle and a matrix that is not readable.
    static func quarterTurn(matrix: [Int32]) -> Int? {
        guard matrix.count == 9 else { return nil }
        let (a, b, c, d) = (Double(matrix[0]), Double(matrix[1]), Double(matrix[3]), Double(matrix[4]))
        guard a * d - b * c > 0 else { return nil }
        let clockwise = atan2(b, a) * 180 / .pi
        let quarters = (clockwise / 90).rounded()
        guard abs(clockwise - quarters * 90) <= toleranceDegrees else { return nil }
        let turn = (Int(quarters) * 90 + 360) % 360
        return turn == 0 ? nil : turn
    }

    static func quarterTurn(_ codecpar: UnsafePointer<AVCodecParameters>) -> Int? {
        let count = Int(codecpar.pointee.nb_coded_side_data)
        guard count > 0, let sideData = codecpar.pointee.coded_side_data else { return nil }
        for index in 0..<count where sideData[index].type == AV_PKT_DATA_DISPLAYMATRIX {
            guard let raw = sideData[index].data, sideData[index].size >= 9 * MemoryLayout<Int32>.size else { return nil }
            let bytes = UnsafeRawPointer(raw)
            return quarterTurn(matrix: (0..<9).map { bytes.loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self) })
        }
        return nil
    }
}
