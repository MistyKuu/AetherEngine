import Foundation

/// A picture that left the receiver while the receiver kept the sound.
enum HeldPictureLoss {
    case waiting
    /// The session was rebuilt for it once, on the receiver's address.
    case rebuilt
}

extension AetherEngine {
    enum PictureLossStep { case wait, comeBack, rebuild, end }

    static let pictureLossGraceSeconds = 3.0

    /// What to do about it once the grace is over. While another app holds the audio session, or the user has paused,
    /// nothing can bring the picture back yet, and the end of either asks again.
    nonisolated static func pictureLossStep(_ loss: HeldPictureLoss, external: Bool, receiverKeepsTheSound: Bool,
                                            interrupted: Bool, playing: Bool) -> PictureLossStep {
        if external { return .comeBack }
        guard receiverKeepsTheSound else { return .end }
        // A picture that one rebuild did not bring back is off the receiver for another reason. The address plays on
        // this device too, so nothing more is done until the route leaves.
        return !interrupted && playing && loss == .waiting ? .rebuild : .wait
    }
}
