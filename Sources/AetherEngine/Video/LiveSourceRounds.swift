import CryptoKit
import Foundation

/// Tells a live source that is stuck in the past from one that goes on.
///
/// An origin whose encoder has died can air the last stretch it holds over and over on the connection it has, while a
/// new connection leads to live. A channel that is a file played in a loop looks the same from here, and there a new
/// connection begins the same file once more. So a stretch that comes round for the second time is worth
/// one new connection, and no other until the source has brought new media.
///
/// A round is a step of the clock with a keyframe behind it that was played before. Files that open on the same
/// ident do that too, but what follows there is new. Pump-thread-only. It keeps digests, never payloads.
struct LiveSourceRounds {
    static let roundsThatAreStuck = 2
    /// Different new keyframes in a row that are new media, and not a picture cut off by a loss.
    static let keyframesOfNewMedia = 3
    static let newConnectionSeconds: TimeInterval = 10
    static let rememberedKeyframes = LiveClockRestartCheck.rememberedKeyframes

    enum Finding { case nothing, newMedia, stuck }

    private var played: [SHA256.Digest: Int] = [:]
    private var order: [SHA256.Digest] = []
    private(set) var newInARow: Set<SHA256.Digest> = []
    private var lastSeconds: Double?
    private var isBehindStep = false
    private var rounds = 0
    private var steppedAt: Date?
    private var hasOpenedAgain = false

    /// One picture the pump has accepted, at `seconds` of the source clock. `connectionReplacedAt` is when the reader
    /// had a new connection last: a source that airs the same on every one of them needs no other.
    mutating func observe(seconds: Double, keyframe: SHA256.Digest?, connectionReplacedAt: Date?,
                          now: Date = Date()) -> Finding {
        if let lastSeconds, isStep(seconds - lastSeconds) {
            if let connectionReplacedAt, isRecent(connectionReplacedAt, now: now) { rounds = 0 }
            steppedAt = now
            isBehindStep = true
        }
        lastSeconds = seconds
        guard let keyframe else { return .nothing }
        let isKnown = played[keyframe] != nil
        remember(keyframe)
        return isKnown ? known() : new(keyframe)
    }

    /// A new connection goes on where the one before it stopped.
    func onNewConnection() -> Self {
        var result = self
        result.lastSeconds = nil
        result.isBehindStep = false
        result.rounds = 0
        result.steppedAt = nil
        return result
    }

    /// Reopening has not helped lately. It is not tried again before there is new media.
    mutating func noteOpenedAgain() { hasOpenedAgain = true }

    /// The reader has the next connection before the pump is through with what the one before it sent.
    private func isRecent(_ replacedAt: Date, now: Date) -> Bool {
        if let steppedAt, replacedAt > steppedAt { return true }
        return now.timeIntervalSince(replacedAt) < Self.newConnectionSeconds
    }

    private func isStep(_ seconds: Double) -> Bool {
        seconds <= -HLSSegmentProducer.discontinuityBackwardThresholdSeconds
            || seconds >= HLSSegmentProducer.discontinuityThresholdSeconds
    }

    private mutating func known() -> Finding {
        newInARow.removeAll()
        guard isBehindStep else { return .nothing }
        isBehindStep = false
        rounds += 1
        guard rounds >= Self.roundsThatAreStuck, !hasOpenedAgain else { return .nothing }
        hasOpenedAgain = true
        return .stuck
    }

    private mutating func new(_ keyframe: SHA256.Digest) -> Finding {
        isBehindStep = false
        rounds = 0
        guard newInARow.count < Self.keyframesOfNewMedia else { return .nothing }
        newInARow.insert(keyframe)
        guard newInARow.count == Self.keyframesOfNewMedia else { return .nothing }
        hasOpenedAgain = false
        return .newMedia
    }

    private mutating func remember(_ keyframe: SHA256.Digest) {
        order.append(keyframe)
        played[keyframe, default: 0] += 1
        guard order.count > Self.rememberedKeyframes else { return }
        let expired = order.removeFirst()
        let left = (played[expired] ?? 1) - 1
        played[expired] = left > 0 ? left : nil
    }
}
