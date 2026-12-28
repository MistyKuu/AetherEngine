import Foundation

/// One rising timeline for a recorded live source whose clock steps.
///
/// The writer gets the source's own timestamps. A channel made of files starts its clock again with every
/// file, and libavformat lifts the first restart by 2^33 and takes the lift back later. A step forward left a
/// hole of a day in the file, and behind a step back every packet was lifted to one tick past the last one, so
/// the rest of the recording collapsed into an instant.
///
/// The picture carries on one frame behind its last one. A sound stream moves by what the picture moved by,
/// also when it reads one 33-bit wrap away, and one that crosses the step first is corrected when the picture
/// follows. Sound that would land on sound already written is dropped. A picture that is missing while the sound
/// goes on is a hole and no step.
struct RecordingTimeline {
    static let backwardSeconds = 1.5
    static let forwardSeconds = 10.0
    static let nearPictureSeconds = 10.0
    static let wrapSeconds = 8_589_934_592.0 / 90_000

    private struct Track {
        var raw: Double
        var interval = 0.0
        var offset = 0.0
        var written: Double
        var aheadOfPicture = false
        var catchesUp = false
    }

    private let picture: Int32?
    private var tracks: [Int32: Track] = [:]

    init(picture: Int32?) { self.picture = picture }

    /// Where a packet goes, as an offset in seconds to add to its timestamps. nil when it has to be dropped.
    mutating func offset(stream: Int32, raw: Double) -> Double? {
        guard raw.isFinite else { return 0 }
        guard var track = tracks[stream] else {
            let offset = sharedOffset(raw: raw, within: Self.nearPictureSeconds) ?? 0
            tracks[stream] = Track(raw: raw, offset: offset, written: raw + offset)
            return offset
        }
        let step = raw - track.raw
        if step <= -Self.backwardSeconds || (step >= Self.forwardSeconds && !isHoleInPicture(stream, to: raw, step: step)) {
            let carriedOn = track.raw + track.interval + track.offset - raw
            if stream == picture {
                track.offset = carriedOn
                tracks[stream] = track
                correctSound(pictureAt: raw + carriedOn)
            } else if let shared = sharedOffset(raw: raw, within: min(Self.nearPictureSeconds, abs(step) / 2)) {
                track.offset = shared
                track.catchesUp = true
            } else {
                track.offset = carriedOn
                track.aheadOfPicture = picture != nil
            }
        } else if step > 0 {
            track.interval = step
        }
        track.raw = raw
        let at = raw + track.offset
        if track.catchesUp, at <= track.written {
            tracks[stream] = track
            return nil
        }
        track.catchesUp = false
        track.written = max(track.written, at)
        tracks[stream] = track
        return track.offset
    }

    /// Sound that read its way to where the picture comes back says the picture was missing, not that the clock
    /// stepped. The hole stays in the file, closing it would leave the two apart.
    private func isHoleInPicture(_ stream: Int32, to raw: Double, step: Double) -> Bool {
        guard stream == picture else { return false }
        return tracks.contains { index, track in
            index != picture && !track.aheadOfPicture
                && abs(track.raw - raw) < min(Self.nearPictureSeconds, step / 2)
        }
    }

    private mutating func correctSound(pictureAt: Double) {
        for (stream, track) in tracks where stream != picture && track.aheadOfPicture {
            var corrected = track
            corrected.aheadOfPicture = false
            if let shared = sharedOffset(raw: track.raw, within: Self.nearPictureSeconds, pictureAt: pictureAt) {
                corrected.offset = shared
                corrected.catchesUp = true
            }
            tracks[stream] = corrected
        }
    }

    private func sharedOffset(raw: Double, within tolerance: Double, pictureAt: Double? = nil) -> Double? {
        guard let picture, let leader = tracks[picture] else { return nil }
        let at = pictureAt ?? leader.written
        return [leader.offset, leader.offset - Self.wrapSeconds, leader.offset + Self.wrapSeconds]
            .first { abs(raw + $0 - at) < tolerance }
    }
}
