import Foundation

/// One answer for both streams where a jump ahead lies near the length from which a stream is rebased. Each stream
/// meets one loss with its own length: 9.96 s in the sound and 10.00 s in the picture. Asked one by one, one keeps
/// the hole and the other closes it, and the two stand ten seconds apart from there on.
struct LiveLossPair {
    static let nearLineSeconds = 1.0
    static let sameJumpSeconds = 0.5
    /// How far apart in the source the two streams may meet one loss.
    static let sameLossSeconds = 5.0

    private var first: (isVideo: Bool, seconds: Double, from: Double, closes: Bool)?

    /// Whether the jump of `seconds` behind the source time `from` is closed. `lineSeconds` is the length from
    /// which a stream closes one by itself.
    mutating func closes(seconds: Double, from: Double, isVideo: Bool, lineSeconds: Double) -> Bool {
        let alone = seconds >= lineSeconds
        guard abs(seconds - lineSeconds) < Self.nearLineSeconds else { return alone }
        if let first, first.isVideo != isVideo, abs(first.seconds - seconds) < Self.sameJumpSeconds,
           abs(first.from - from) < Self.sameLossSeconds {
            self.first = nil
            return first.closes
        }
        first = (isVideo, seconds, from, alone)
        return alone
    }
}
