import Foundation

/// Tells a short forward jump of a live source's clock from media that one stream alone has lost.
///
/// A live MPEG-TS source can step its clock a few seconds ahead in the middle of a program, with no
/// discontinuity flag and nothing missing, or lose a burst of every stream at once. Either way both
/// streams resume the same distance ahead. Written out as it is, that distance is a hole: picture and
/// sound stand still for its length. A gap in ONE stream is different. The other stream plays on
/// through it, so closing the gap would leave the two apart for good.
///
/// The native pump writes packets as it reads them and cannot take a decision back, so it decides
/// before it writes: on a jump in one stream it reads ahead until the other stream has answered, and
/// feeds what it read here. The software path's `LiveTimelineFold` folds first and takes the fold
/// back, which a decoder can absorb and a written segment cannot. Pump-thread-only.
struct LiveShortJumpCheck: Sendable {
    enum Verdict: Equatable, Sendable {
        /// The other stream made the jump too: the source's clock moved, or a burst of both was lost.
        case bothStreams
        /// The other stream played on: only the first one has a gap.
        case oneStream
        /// Not enough of the other stream has been read yet.
        case undecided
    }

    /// The shortest and the longest jump this check answers. From `longestSeconds` on the pump
    /// rebases without asking (`HLSSegmentProducer.discontinuityThresholdSeconds`).
    static let shortestSeconds = LiveTimelineFold.shortForwardSeconds
    /// The shortest one behind an HLS ingest. A playlist is cut where its media changes, so a second between two
    /// of its segments is a clock that stepped; on a bare transport stream it can be the streams' own spacing.
    static let shortestIngestSeconds = 0.5
    static let longestSeconds = HLSSegmentProducer.discontinuityThresholdSeconds
    /// How close the two streams' jumps have to be in length to be the same one. They differ by the
    /// streams' packet spacing and by how far apart the two stood in the file.
    /// Never more than half the jump, or a stream that did not jump at all would pass for one that did.
    static func sameJumpTolerance(_ seconds: Double) -> Double {
        min(LiveTimelineFold.adoptToleranceSeconds, seconds / 2)
    }
    /// How far the other stream plays on, without a jump, before the gap counts as the first one's alone.
    static let playedOnSeconds = LiveTimelineFold.lossEvidenceSeconds
    /// How far the stream that jumped runs on while the other one says nothing before the wait ends. That one
    /// has stopped, and nothing comes out while the pump reads ahead.
    static let longestWaitSeconds = 2.0
    /// Packets of the picture and the played sound the pump reads ahead for one decision, and packets of every
    /// stream. Past either the jump is left as it is.
    static let maximumLookaheadPackets = 512
    static let maximumPacketsRead = 4096

    static func isShortJump(_ seconds: Double, shortest: Double = shortestSeconds) -> Bool {
        seconds >= shortest && seconds < longestSeconds
    }

    private let jumpSeconds: Double
    private let shortest: Double
    private let jumpedFrom: Double
    private var otherStartedAt: Double
    private var otherNewest: Double
    private var jumpedFirst = Double.nan

    /// `jumpSeconds` is how far the first stream jumped, `otherStreamSeconds` the newest source time
    /// of the other stream when it did (`.nan` when that stream has not delivered yet).
    /// `jumpedFromSeconds` is where the first stream stood before its jump. Broadcast streams send the
    /// picture a second or more ahead of its sound, and the sound up to that point is no playing on.
    init(jumpSeconds: Double, otherStreamSeconds: Double, jumpedFromSeconds: Double,
         shortest: Double = Self.shortestSeconds) {
        self.jumpSeconds = jumpSeconds
        self.shortest = shortest
        jumpedFrom = jumpedFromSeconds
        otherStartedAt = otherStreamSeconds
        otherNewest = otherStreamSeconds
    }

    /// The next packet of the stream that jumped, at `seconds` of source time.
    mutating func jumpedStreamPacket(atSeconds seconds: Double) -> Verdict {
        guard seconds.isFinite else { return .undecided }
        if jumpedFirst.isNaN { jumpedFirst = seconds }
        return seconds - jumpedFirst >= Self.longestWaitSeconds ? .oneStream : .undecided
    }

    /// The next packet of the other stream, in read order, at `seconds` of source time.
    mutating func otherStreamPacket(atSeconds seconds: Double) -> Verdict {
        guard seconds.isFinite else { return .undecided }
        guard otherNewest.isFinite else {
            otherStartedAt = seconds
            otherNewest = seconds
            return .undecided
        }
        let step = seconds - otherNewest
        otherNewest = seconds
        if step >= shortest, abs(step - jumpSeconds) < Self.sameJumpTolerance(jumpSeconds) {
            return .bothStreams
        }
        return seconds - max(otherStartedAt, jumpedFrom) >= Self.playedOnSeconds ? .oneStream : .undecided
    }
}

/// Pairs the two streams across a forward jump that lies on `longestSeconds` itself. Picture and sound step by
/// their own packet spacing more or less, so a clock that jumps ten seconds is 10.04 s in one and 9.98 s in
/// the other: one is rebased without asking and the other is a short jump nobody makes behind it. Left at
/// that, sound and picture drift apart by the whole jump, every time.
struct LiveLongJumpPair: Sendable {
    private var crossing: (isVideo: Bool, seconds: Double)?

    /// A stream was rebased over `seconds` ahead. The other one is still to come, unless it went first.
    mutating func rebased(seconds: Double, isVideo: Bool) {
        let closesPair = crossing?.isVideo == isVideo
        crossing = closesPair || seconds < LiveShortJumpCheck.shortestIngestSeconds ? nil : (!isVideo, seconds)
    }

    /// Whether the short jump of `seconds` is this stream's side of the long one the other stream was rebased
    /// over. Two short sides are `LiveShortJumpCheck`'s. The pair closes with this stream's own rebase
    /// (`rebased`): closed here, that rebase would open the next one.
    func isOtherSide(seconds: Double, isVideo: Bool) -> Bool {
        guard let other = crossing, other.isVideo == isVideo, other.seconds >= LiveShortJumpCheck.longestSeconds,
              abs(other.seconds - seconds) < LiveShortJumpCheck.sameJumpTolerance(seconds) else { return false }
        return true
    }
}

/// Keeps one answer for both streams where media are missing. The hole of a loss stays, and each stream meets it
/// with its own length: 9.96 s in the sound and 10.00 s in the picture. Asked one by one, the sound kept its hole
/// and the picture was rebased over the same loss, and the two stood ten seconds apart from there on.
struct LiveLossPair: Sendable {
    /// How far apart in the source the two streams may meet one loss. Broadcast streams send the picture a
    /// second or more ahead of its sound.
    static let sameLossSeconds = 5.0

    private var awaited: (isVideo: Bool, seconds: Double, from: Double)?

    /// A stream kept the hole of `seconds` it has behind the source time `from`.
    mutating func kept(seconds: Double, from: Double, isVideo: Bool) {
        let closesPair = awaited?.isVideo == isVideo
        awaited = closesPair ? nil : (!isVideo, seconds, from)
    }

    /// Whether the jump of `seconds` is this stream's side of a hole the other one kept.
    func isOtherSide(seconds: Double, from: Double, isVideo: Bool) -> Bool {
        guard let awaited, awaited.isVideo == isVideo, seconds > 0 else { return false }
        return abs(awaited.seconds - seconds) < LiveShortJumpCheck.sameJumpTolerance(seconds)
            && abs(awaited.from - from) < Self.sameLossSeconds
    }
}
