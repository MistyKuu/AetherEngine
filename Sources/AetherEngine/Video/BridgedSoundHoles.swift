import Foundation

/// The holes in a live sound track that a bridge has to be told about: it plays what it is fed back to back.
///
/// A jump of the clock alone is no proof of a hole. One wrong timestamp makes one, for all the frames that share it,
/// and sound told of it stays late for good. So a hole counts when the picture has the same one, for a loss takes
/// both, or when the sound has gone on behind it for a second. And none counts in the first second: the parser
/// places the first packets of HE-AAC at half their length, before it knows of the second half.
struct BridgedSoundHoles {
    static let settledSeconds = 1.0
    /// How far apart the two streams may meet one loss, in the source and in what they miss.
    static let sameLossSeconds = 5.0
    static let sameLengthSeconds = 0.5

    private struct Step {
        /// Below zero for a clock that went back.
        let seconds: Double
        let from: Double
        var next: Double
        var played = 0.0
    }

    private let shortestSeconds: Double
    private var firstSeconds: Double?
    /// Where the sound that was fed ends, had the clock not jumped.
    private var endSeconds = Double.nan
    private var step: Step?
    private var pictureHole: (seconds: Double, from: Double)?

    init(shortestSeconds: Double) { self.shortestSeconds = shortestSeconds }

    /// Behind a rebase the track is measured anew. It has long settled.
    mutating func reset() {
        step = nil
        pictureHole = nil
        if firstSeconds != nil { firstSeconds = -.infinity }
        endSeconds = .nan
    }

    /// The picture misses `seconds` behind the source time `from`. The hole of the sound this confirms, if any.
    mutating func pictureMisses(seconds: Double, from: Double) -> Double? {
        guard seconds >= shortestSeconds else { return nil }
        pictureHole = (seconds, from)
        return confirmedByPicture()
    }

    /// The next packet. The seconds that are missing, once that is certain.
    mutating func observe(startSeconds: Double, durationSeconds: Double) -> Double? {
        guard let firstSeconds, !endSeconds.isNaN, startSeconds - firstSeconds >= Self.settledSeconds else {
            if self.firstSeconds == nil { self.firstSeconds = startSeconds }
            endSeconds = startSeconds + durationSeconds
            return nil
        }
        let jump = startSeconds - endSeconds
        if abs(jump) < shortestSeconds {
            step = nil
            endSeconds = startSeconds + durationSeconds
            return nil
        }
        if step == nil || abs(startSeconds - step!.next) >= shortestSeconds {
            step = Step(seconds: jump, from: endSeconds, next: startSeconds)
        }
        step!.next = startSeconds + durationSeconds
        step!.played += durationSeconds
        endSeconds += durationSeconds
        if step!.played >= Self.settledSeconds { return taken() }
        return confirmedByPicture()
    }

    private mutating func confirmedByPicture() -> Double? {
        guard let step, let pictureHole, step.seconds > 0,
              abs(step.seconds - pictureHole.seconds) < Self.sameLengthSeconds,
              abs(step.from - pictureHole.from) < Self.sameLossSeconds else { return nil }
        self.pictureHole = nil
        return taken()
    }

    private mutating func taken() -> Double? {
        guard let step else { return nil }
        self.step = nil
        endSeconds = step.next
        return step.seconds > 0 ? step.seconds : nil
    }
}
