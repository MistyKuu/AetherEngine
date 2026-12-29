import CoreVideo
import Foundation
import VideoToolbox

/// Turns decoded frames upright on the software path, for a source whose display matrix asks for a quarter
/// turn (`VideoTurnSignal`). The loopback path needs none of this: its init carries the matrix and AVPlayer
/// turns the picture itself.
///
/// The frame is turned before it reaches the renderer, so everything that reads it afterwards (the display
/// layer, picture in picture, the published display size, subtitles) sees an upright picture.
final class PictureTurner: @unchecked Sendable {
    let clockwiseDegrees: Int
    private let lock = NSLock()
    private var session: VTPixelRotationSession?
    private var pool: CVPixelBufferPool?
    private var poolShape: Shape?
    private var failedInARow = 0
    private let rotate: Rotate

    typealias Rotate = @Sendable (VTPixelRotationSession, CVPixelBuffer, CVPixelBuffer) -> OSStatus

    /// The system takes a session away, for one when the phone is locked or the app leaves the screen, and a new one
    /// works again. After this many frames in a row that could not be turned, only every `framesBetweenAttempts`th
    /// is tried, so a source that can never be turned costs next to nothing.
    static let failuresBeforeResting = 5
    static let framesBetweenAttempts = 30

    private struct Shape: Equatable {
        let width: Int
        let height: Int
        let format: OSType
    }

    init?(clockwiseDegrees: Int?, rotate: @escaping Rotate = { VTPixelRotationSessionRotateImage($0, $1, $2) }) {
        guard let clockwiseDegrees, Self.rotation(clockwiseDegrees) != nil else { return nil }
        self.rotate = rotate
        self.clockwiseDegrees = clockwiseDegrees
    }

    deinit {
        if let session { VTPixelRotationSessionInvalidate(session) }
    }

    static func rotation(_ clockwiseDegrees: Int) -> CFString? {
        switch clockwiseDegrees {
        case 90: return kVTRotation_CW90
        case 180: return kVTRotation_180
        case 270: return kVTRotation_CCW90
        default: return nil
        }
    }

    static func swapsSides(_ clockwiseDegrees: Int) -> Bool {
        clockwiseDegrees == 90 || clockwiseDegrees == 270
    }

    /// The upright frame, or the frame as it came when it cannot be turned.
    func upright(_ frame: CVPixelBuffer) -> CVPixelBuffer {
        lock.lock()
        defer { lock.unlock() }
        guard !restsOnThisFrame else {
            failedInARow += 1
            return frame
        }
        guard let turned = rotated(frame) ?? rotated(frame) else {
            failedInARow += 1
            return frame
        }
        if failedInARow > 0 {
            EngineLog.emit("[SWHost] the picture is turned again after \(failedInARow) frame(s)", category: .swPlayback)
        }
        failedInARow = 0
        carryAttachments(from: frame, to: turned)
        return turned
    }

    private var restsOnThisFrame: Bool {
        failedInARow >= Self.failuresBeforeResting && failedInARow % Self.framesBetweenAttempts != 0
    }

    /// A failure takes the session with it, so the next attempt, on the same frame, starts with a new one.
    private func rotated(_ frame: CVPixelBuffer) -> CVPixelBuffer? {
        guard let session = readySession(), let turned = blankFrame(for: frame) else {
            dropSession(because: "no session or buffer")
            return nil
        }
        let status = rotate(session, frame, turned)
        guard status == noErr else {
            dropSession(because: "status \(status)")
            return nil
        }
        return turned
    }

    private func dropSession(because reason: String) {
        if let session { VTPixelRotationSessionInvalidate(session) }
        session = nil
        guard failedInARow == 0 else { return }
        EngineLog.emit("[SWHost] a frame could not be turned by \(clockwiseDegrees) degrees (\(reason)); trying a new session",
                       category: .swPlayback)
    }

    func loseSessionForTesting() {
        lock.withLock { if let session { VTPixelRotationSessionInvalidate(session) } }
    }

    private func readySession() -> VTPixelRotationSession? {
        if let session { return session }
        var made: VTPixelRotationSession?
        guard VTPixelRotationSessionCreate(kCFAllocatorDefault, &made) == noErr, let made,
              let rotation = Self.rotation(clockwiseDegrees),
              VTSessionSetProperty(made, key: kVTPixelRotationPropertyKey_Rotation, value: rotation) == noErr else { return nil }
        session = made
        return made
    }

    private func blankFrame(for frame: CVPixelBuffer) -> CVPixelBuffer? {
        let swaps = Self.swapsSides(clockwiseDegrees)
        let (width, height) = (CVPixelBufferGetWidth(frame), CVPixelBufferGetHeight(frame))
        let shape = Shape(width: swaps ? height : width, height: swaps ? width : height,
                          format: CVPixelBufferGetPixelFormatType(frame))
        if shape != poolShape {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: shape.format,
                kCVPixelBufferWidthKey: shape.width,
                kCVPixelBufferHeightKey: shape.height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any],
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            pool = nil
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
            poolShape = shape
        }
        guard let pool else { return nil }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &made)
        return made
    }

    /// Colour and HDR metadata come along. A pixel shape trades its sides with the picture, and an aperture
    /// describes the coded frame, so it stays behind.
    private func carryAttachments(from frame: CVPixelBuffer, to turned: CVPixelBuffer) {
        CVBufferRemoveAllAttachments(turned)
        CVBufferPropagateAttachments(frame, turned)
        CVBufferRemoveAttachment(turned, kCVImageBufferCleanApertureKey)
        guard Self.swapsSides(clockwiseDegrees),
              let pixel = CVBufferCopyAttachment(frame, kCVImageBufferPixelAspectRatioKey, nil) as? [CFString: Any],
              let across = pixel[kCVImageBufferPixelAspectRatioHorizontalSpacingKey],
              let down = pixel[kCVImageBufferPixelAspectRatioVerticalSpacingKey] else { return }
        let swapped: [CFString: Any] = [
            kCVImageBufferPixelAspectRatioHorizontalSpacingKey: down,
            kCVImageBufferPixelAspectRatioVerticalSpacingKey: across,
        ]
        CVBufferSetAttachment(turned, kCVImageBufferPixelAspectRatioKey, swapped as CFDictionary, .shouldPropagate)
    }
}
