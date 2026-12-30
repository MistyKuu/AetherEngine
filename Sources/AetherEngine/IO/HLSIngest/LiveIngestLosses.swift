import Foundation
import os

/// Where a live HLS ingest left media out of the stream it hands over: a segment the origin answered with 404,
/// or the ones a sliding window dropped before they were fetched.
///
/// The producer sees both as a forward jump of the clock in every stream, exactly like a source that steps
/// its clock with nothing missing. Only the ingest can tell the two apart, and it tells them by place: the
/// reader runs ahead of the producer, and two jumps can be of one length.
final class LiveIngestLosses: Sendable {
    private struct Loss {
        let byte: Int64
        let segment: Int
    }

    /// Losses kept. One that lies this far back has long been read past.
    static let kept = 32
    /// How many segments past a loss the demuxer may already have taken in when the packets behind it come out,
    /// for a stream whose packets carry no place.
    static let segmentsReadAhead = 1

    private let losses = OSAllocatedUnfairLock(initialState: [Loss]())

    /// Media is missing in front of the byte that is written next.
    func note(beforeByte byte: Int64, segment: Int) {
        losses.withLock {
            $0.append(Loss(byte: byte, segment: segment))
            if $0.count > Self.kept { $0.removeFirst($0.count - Self.kept) }
        }
    }

    /// Whether media is missing between two packets of one stream that start at these bytes.
    func lie(after previous: Int64, upTo next: Int64) -> Bool {
        losses.withLock { $0.contains { $0.byte > previous && $0.byte <= next } }
    }

    /// The same for fMP4, whose demuxer starts its byte count again with every segment (`FragmentedLiveIndexTrim`).
    func lieAt(segmentsRead: Int) -> Bool {
        losses.withLock { $0.contains { (0...Self.segmentsReadAhead).contains(segmentsRead - $0.segment) } }
    }
}
