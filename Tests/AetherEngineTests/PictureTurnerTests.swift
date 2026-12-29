import CoreVideo
import Testing
import VideoToolbox
@testable import AetherEngine

/// A film filmed upright on the software path: the frame is turned before the renderer sees it.
struct PictureTurnerTests {
    private func frame(width: Int, height: Int, format: OSType) -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attributes as CFDictionary, &made)
        let buffer = made!
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for y in 0..<height {
            for x in 0..<width {
                let value = UInt8(40 + (x * 2 / width) * 60 + (y * 2 / height) * 120)
                if format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange {
                    luma.storeBytes(of: UInt16(value) << 8, toByteOffset: y * stride + x * 2, as: UInt16.self)
                } else {
                    luma.storeBytes(of: value, toByteOffset: y * stride + x, as: UInt8.self)
                }
            }
        }
        let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!
        memset(chroma, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * (height / 2))
        return buffer
    }

    private func corners(_ buffer: CVPixelBuffer) -> [Int] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let (width, height) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let deep = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        return [(1, 1), (3, 1), (1, 3), (3, 3)].map { across, down in
            let at = (height * down / 4) * stride + (width * across / 4) * (deep ? 2 : 1)
            let value = deep ? Int(luma.loadUnaligned(fromByteOffset: at, as: UInt16.self) >> 8) : Int(luma.load(fromByteOffset: at, as: UInt8.self))
            return Int((Double(value - 40) / 60).rounded())
        }
    }

    @Test("the picture is turned clockwise by what the source asks for", arguments: [
        (90, [2, 0, 3, 1]), (180, [3, 2, 1, 0]), (270, [1, 3, 0, 2]),
    ], [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
    func turns(_ asked: (degrees: Int, corners: [Int]), format: OSType) throws {
        let source = frame(width: 320, height: 180, format: format)
        #expect(corners(source) == [0, 1, 2, 3])
        let turned = try #require(PictureTurner(clockwiseDegrees: asked.degrees)).upright(source)
        #expect(corners(turned) == asked.corners)
        #expect(CVPixelBufferGetWidth(turned) == (asked.degrees == 180 ? 320 : 180))
        #expect(CVPixelBufferGetHeight(turned) == (asked.degrees == 180 ? 180 : 320))
        #expect(CVPixelBufferGetPixelFormatType(turned) == format)
    }

    @Test("colour comes along, the pixel shape trades its sides and the coded aperture stays behind")
    func attachments() throws {
        let source = frame(width: 320, height: 180, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        CVBufferSetAttachment(source, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(source, kCVImageBufferPixelAspectRatioKey, [
            kCVImageBufferPixelAspectRatioHorizontalSpacingKey: 64, kCVImageBufferPixelAspectRatioVerticalSpacingKey: 45,
        ] as CFDictionary, .shouldPropagate)
        CVBufferSetAttachment(source, kCVImageBufferCleanApertureKey, [kCVImageBufferCleanApertureWidthKey: 300] as CFDictionary, .shouldPropagate)
        let turned = try #require(PictureTurner(clockwiseDegrees: 90)).upright(source)
        #expect(CVBufferCopyAttachment(turned, kCVImageBufferTransferFunctionKey, nil) as? String == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        let pixel = try #require(CVBufferCopyAttachment(turned, kCVImageBufferPixelAspectRatioKey, nil) as? [CFString: Int])
        #expect(pixel[kCVImageBufferPixelAspectRatioHorizontalSpacingKey] == 45)
        #expect(pixel[kCVImageBufferPixelAspectRatioVerticalSpacingKey] == 64)
        #expect(CVBufferCopyAttachment(turned, kCVImageBufferCleanApertureKey, nil) == nil)
    }

    @Test("a session the system took away is replaced on the same frame")
    func replacesALostSession() throws {
        let source = frame(width: 320, height: 180, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let turner = try #require(PictureTurner(clockwiseDegrees: 90))
        #expect(corners(turner.upright(source)) == [2, 0, 3, 1])
        turner.loseSessionForTesting()
        #expect(corners(turner.upright(source)) == [2, 0, 3, 1])
    }

    @Test("frames that fail are shown as coded, tried ever more rarely, and turned again once it works",
          arguments: [1, 4, 5, 29, 30, 31, 300])
    func comesBack(_ failingFrames: Int) throws {
        final class Fault: @unchecked Sendable { var isOn = true; var attempts = 0 }
        let fault = Fault()
        let source = frame(width: 320, height: 180, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let turner = try #require(PictureTurner(clockwiseDegrees: 90) { session, from, to in
            fault.attempts += 1
            return fault.isOn ? kVTInvalidSessionErr : VTPixelRotationSessionRotateImage(session, from, to)
        })
        for _ in 0..<failingFrames { #expect(turner.upright(source) === source) }
        #expect(fault.attempts <= 2 * (5 + failingFrames / 30))
        fault.isOn = false
        let waited = (1...31).first { _ in turner.upright(source) !== source }
        #expect(waited != nil && waited! <= (failingFrames < 5 ? 1 : 30), "\(String(describing: waited))")
        #expect(turner.upright(source) !== source)
    }

    @Test("an upright source has no turner")
    func upright() {
        #expect(PictureTurner(clockwiseDegrees: nil) == nil)
        #expect(PictureTurner(clockwiseDegrees: 0) == nil)
        #expect(PictureTurner(clockwiseDegrees: 45) == nil)
    }
}
