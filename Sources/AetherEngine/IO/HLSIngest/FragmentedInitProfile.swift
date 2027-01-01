import Foundation

/// The picture a run of fMP4 segments carries, as the muxer and a recording need it told.
struct LivePictureConfig: Equatable, Sendable {
    let isHEVC: Bool
    let width: Int32
    let height: Int32
    /// The payload of `avcC` or `hvcC`.
    let record: [UInt8]

    /// The parameter sets of the record, each behind a length of the size the samples use. Empty when the record
    /// cannot be read.
    var lengthPrefixedParameterSets: [UInt8] {
        isHEVC ? hevcSets() : h264Sets()
    }

    /// Bytes of the length in front of each NAL unit of a sample.
    var nalLengthSize: Int? {
        let at = isHEVC ? 21 : 4
        return record.count > at ? Int(record[at] & 3) + 1 : nil
    }

    private func h264Sets() -> [UInt8] {
        guard record.count > 6, let size = nalLengthSize else { return [] }
        var out: [UInt8] = []
        var at = 5
        for mask in [UInt8(0x1F), 0xFF] {
            guard at < record.count else { return [] }
            let count = Int(record[at] & mask)
            at += 1
            guard append(count, from: &at, size: size, to: &out) else { return [] }
        }
        return out
    }

    private func hevcSets() -> [UInt8] {
        guard record.count > 22, let size = nalLengthSize else { return [] }
        var out: [UInt8] = []
        var at = 23
        for _ in 0..<Int(record[22]) {
            guard at + 3 <= record.count else { return [] }
            let count = Int(InitSegmentBoxes.readUInt16BE(record, at: at + 1))
            at += 3
            guard append(count, from: &at, size: size, to: &out) else { return [] }
        }
        return out
    }

    private func append(_ count: Int, from at: inout Int, size: Int, to out: inout [UInt8]) -> Bool {
        for _ in 0..<count {
            guard at + 2 <= record.count else { return false }
            let length = Int(InitSegmentBoxes.readUInt16BE(record, at: at))
            at += 2
            guard at + length <= record.count, size == 4 || length < 1 << (8 * size) else { return false }
            out.append(contentsOf: InitSegmentBoxes.bigEndian(UInt32(length)).suffix(size))
            out.append(contentsOf: record[at..<at + length])
            at += length
        }
        return true
    }
}

/// What an fMP4 init section says about its tracks, to tell whether the fragments of another quality can go on
/// in a stream FFmpeg opened with this one. Its `mp4` demuxer reads one `moov` and takes sizes, times and sample
/// positions from the fragments, so the picture may change. Track numbers, clocks, edit lists, fragment defaults
/// and the sound's configuration may not.
struct FragmentedInitProfile: Equatable, Sendable {
    struct Track: Equatable, Sendable {
        let id: UInt32
        let handler: String
        let timescale: UInt32
        /// A picture's without the start it skips.
        let edits: [UInt8]
        let fragmentDefaults: [UInt8]
        let sampleEntry: String
        /// A sound track's configuration. Empty for picture.
        let sound: [UInt8]
        /// Bytes of a NAL length. Zero for sound.
        let nalLengthSize: Int
    }

    let tracks: [Track]
    let picture: LivePictureConfig
    let pictureTrackID: UInt32
    /// Media time the picture's edit list skips at the start.
    let skippedStart: Int64

    private static let pictureEntries = ["avc1": false, "avc3": false, "hvc1": true, "hev1": true]
    private static let visualEntryBytes = 78
    private static let soundEntryBytes = 28

    func carriesOn(into next: FragmentedInitProfile) -> Bool {
        tracks == next.tracks && pictureTrackID == next.pictureTrackID
    }

    init?(_ data: Data) {
        let init_ = InitSegmentBoxes(data)
        guard let moov = init_.moov else { return nil }
        let extends = init_.child(moov, "mvex").map { init_.boxes($0.payload, $0.end).filter { $0.type == "trex" } } ?? []
        var tracks: [Track] = []
        var picture: (LivePictureConfig, UInt32, Int64)?
        for trak in init_.boxes(moov.payload, moov.end) where trak.type == "trak" {
            guard let parsed = Self.track(trak, in: init_, extends: extends) else { return nil }
            tracks.append(parsed.track)
            guard let config = parsed.picture else { continue }
            guard picture == nil else { return nil }
            picture = (config, parsed.track.id, parsed.skipped)
        }
        guard let picture else { return nil }
        self.tracks = tracks
        self.picture = picture.0
        pictureTrackID = picture.1
        skippedStart = picture.2
    }

    private static func track(_ trak: InitSegmentBoxes.Box, in boxes: InitSegmentBoxes, extends: [InitSegmentBoxes.Box])
        -> (track: Track, picture: LivePictureConfig?, skipped: Int64)? {
        guard let tkhd = boxes.child(trak, "tkhd"), let mdia = boxes.child(trak, "mdia"),
              let mdhd = boxes.child(mdia, "mdhd"), let hdlr = boxes.child(mdia, "hdlr"),
              let minf = boxes.child(mdia, "minf"), let stbl = boxes.child(minf, "stbl"),
              let stsd = boxes.child(stbl, "stsd"),
              let id = boxes.u32(tkhd.payload + (boxes.u32(tkhd.payload).map { $0 >> 24 } == 1 ? 20 : 12)),
              let timescale = boxes.u32(mdhd.payload + (boxes.u32(mdhd.payload).map { $0 >> 24 } == 1 ? 20 : 12)),
              let handler = boxes.fourcc(hdlr.payload + 8) else { return nil }
        let entries = boxes.boxes(stsd.payload + 8, stsd.end)
        guard entries.count == 1, let entry = entries.first else { return nil }
        let edits = boxes.child(trak, "edts").map { Array(boxes.bytes[$0.payload..<$0.end]) } ?? []
        let defaults = extends.first { boxes.u32($0.payload + 4) == id }
            .map { Array(boxes.bytes[$0.payload..<$0.end]) } ?? []
        func made(edits: [UInt8], sound: [UInt8], nalLengthSize: Int) -> Track {
            Track(id: id, handler: handler, timescale: timescale, edits: edits, fragmentDefaults: defaults,
                  sampleEntry: entry.type, sound: sound, nalLengthSize: nalLengthSize)
        }
        guard handler == "vide" else {
            return (made(edits: edits, sound: soundConfiguration(entry, in: boxes), nalLengthSize: 0), nil, 0)
        }
        guard let config = pictureConfig(entry, in: boxes), let size = config.nalLengthSize,
              !config.lengthPrefixedParameterSets.isEmpty else { return nil }
        let (skipped, rest) = startSkipped(edits)
        return (made(edits: rest, sound: [], nalLengthSize: size), config, skipped)
    }

    private static func pictureConfig(_ entry: InitSegmentBoxes.Box, in boxes: InitSegmentBoxes) -> LivePictureConfig? {
        guard let isHEVC = pictureEntries[entry.type], entry.payload + visualEntryBytes <= entry.end else { return nil }
        let children = boxes.boxes(entry.payload + visualEntryBytes, entry.end)
        // Dolby Vision signals more than the record does, and the muxer keeps what the session started with.
        guard !children.contains(where: { ["dvcC", "dvvC", "dvwC"].contains($0.type) }),
              let record = children.first(where: { $0.type == (isHEVC ? "hvcC" : "avcC") }) else { return nil }
        return LivePictureConfig(
            isHEVC: isHEVC,
            width: Int32(InitSegmentBoxes.readUInt16BE(boxes.bytes, at: entry.payload + 24)),
            height: Int32(InitSegmentBoxes.readUInt16BE(boxes.bytes, at: entry.payload + 26)),
            record: Array(boxes.bytes[record.payload..<record.end]))
    }

    /// The fixed fields and the codec boxes, without the bitrates, which differ between two encodes of one sound.
    private static func soundConfiguration(_ entry: InitSegmentBoxes.Box, in boxes: InitSegmentBoxes) -> [UInt8] {
        guard entry.payload + soundEntryBytes <= entry.end else { return Array(boxes.bytes[entry.payload..<entry.end]) }
        var out = Array(boxes.bytes[entry.payload..<entry.payload + soundEntryBytes])
        for box in boxes.boxes(entry.payload + soundEntryBytes, entry.end) where box.type != "btrt" {
            let bytes = Array(boxes.bytes[box.payload..<box.end])
            out += Array(box.type.utf8) + (box.type == "esds" ? withoutBitrates(bytes) : bytes)
        }
        return out
    }

    /// `esds` from the object type on: that byte and the decoder's own configuration.
    static func withoutBitrates(_ esds: [UInt8]) -> [UInt8] {
        var at = 4
        func descriptor(_ tag: UInt8) -> Int? {
            guard at < esds.count, esds[at] == tag else { return nil }
            at += 1
            var length = 0
            for _ in 0..<4 {
                guard at < esds.count else { return nil }
                let byte = esds[at]
                at += 1
                length = length << 7 | Int(byte & 0x7F)
                if byte & 0x80 == 0 { break }
            }
            return length
        }
        guard descriptor(3) != nil, at + 3 <= esds.count, esds[at + 2] & 0xE0 == 0 else { return esds }
        at += 3
        guard descriptor(4) != nil, at + 13 <= esds.count else { return esds }
        let objectType = esds[at]
        at += 13
        guard let length = descriptor(5), at + length <= esds.count else { return esds }
        return [objectType] + esds[at..<at + length]
    }

    /// What to add to the decode times of `next`'s picture so that its edit list does what this one's does. A quality
    /// without reordered pictures skips no start, one with them skips the first composition offset.
    func pictureShift(for next: FragmentedInitProfile) -> Int64 {
        skippedStart - next.skippedStart
    }

    /// Where the picture of a media segment starts on the demuxer's clock: the decode time of its first fragment
    /// less the start the track's edit list skips. Nil when the segment does not say.
    func pictureStart(ofSegment bytes: Data) -> Int64? {
        let segment = [UInt8](bytes.prefix(Self.fragmentHeaderScanBytes))
        guard let time = pictureTimes(in: segment).first else { return nil }
        return Self.read(time, in: segment) - skippedStart
    }

    /// The segment with its picture's decode times moved. Nil when one of them cannot hold the result.
    func moved(_ segment: Data, by shift: Int64) -> Data? {
        guard shift != 0 else { return segment }
        var bytes = [UInt8](segment)
        for time in pictureTimes(in: bytes) {
            let next = Self.read(time, in: bytes) + shift
            guard next >= 0, time.count == 8 || next <= Int64(UInt32.max) else { return nil }
            bytes.replaceSubrange(time, with: time.count == 8
                ? InitSegmentBoxes.bigEndian64(UInt64(next)) : InitSegmentBoxes.bigEndian(UInt32(next)))
        }
        return Data(bytes)
    }

    private static let fragmentHeaderScanBytes = 256 * 1024

    private static func read(_ time: Range<Int>, in bytes: [UInt8]) -> Int64 {
        time.count == 8
            ? Int64(truncatingIfNeeded: InitSegmentBoxes.readUInt64BE(bytes, at: time.lowerBound) & (UInt64(1) << 62 - 1))
            : Int64(InitSegmentBoxes.readUInt32BE(bytes, at: time.lowerBound))
    }

    /// Where the decode times of the picture's fragments stand, 4 or 8 bytes each.
    private func pictureTimes(in segment: [UInt8]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for moof in InitSegmentBoxes.children(segment, from: 0, to: segment.count) where moof.type == "moof" {
            for traf in InitSegmentBoxes.children(segment, from: moof.payload.lowerBound, to: moof.payload.upperBound)
            where traf.type == "traf" {
                let parts = InitSegmentBoxes.children(segment, from: traf.payload.lowerBound, to: traf.payload.upperBound)
                guard let tfhd = parts.first(where: { $0.type == "tfhd" })?.payload, tfhd.count >= 8,
                      InitSegmentBoxes.readUInt32BE(segment, at: tfhd.lowerBound + 4) == pictureTrackID,
                      let tfdt = parts.first(where: { $0.type == "tfdt" })?.payload, tfdt.count >= 8 else { continue }
                let bytes = segment[tfdt.lowerBound] == 1 ? 8 : 4
                guard tfdt.count >= 4 + bytes else { continue }
                out.append(tfdt.lowerBound + 4..<tfdt.lowerBound + 4 + bytes)
            }
        }
        return out
    }

    /// The start an edit list skips, and the rest of the list, which is empty when it does nothing else. A delay in
    /// front of the one edit that plays belongs to the rest.
    private static func startSkipped(_ edits: [UInt8]) -> (skipped: Int64, rest: [UInt8]) {
        guard let elst = InitSegmentBoxes.children(edits, from: 0, to: edits.count).first(where: { $0.type == "elst" })?.payload,
              elst.count >= 8 else { return (0, edits) }
        let count = Int(InitSegmentBoxes.readUInt32BE(edits, at: elst.lowerBound + 4))
        let timeBytes = edits[elst.lowerBound] == 1 ? 8 : 4
        let entryBytes = 2 * timeBytes + 4
        guard count <= (elst.count - 8) / entryBytes else { return (0, edits) }
        let playing = (0..<count)
            .map { elst.lowerBound + 8 + $0 * entryBytes + timeBytes }
            .filter { edits[$0] & 0x80 == 0 }
        guard playing.count == 1, let at = playing.first else { return (0, edits) }
        let skipped = read(at..<at + timeBytes, in: edits)
        guard count > 1 else { return (skipped, []) }
        var rest = edits
        rest.replaceSubrange(at..<at + timeBytes, with: [UInt8](repeating: 0, count: timeBytes))
        return (skipped, rest)
    }
}

/// The pictures a stream goes through while one demuxer reads it, in the order they were written into it.
struct LivePictureTimeline: Sendable {
    /// A keyframe this far behind the announced start still belongs to it, when the segment opens without one.
    static let longestWaitSeconds = 10.0
    static let toleranceSeconds = 0.1

    private var announced: [(start: Int64, picture: LivePictureConfig)] = []
    private(set) var inEffect: LivePictureConfig?

    mutating func announce(_ picture: LivePictureConfig, from start: Int64) {
        announced.append((start, picture))
    }

    /// The picture from the keyframe at `dts` on, nil while it is the one the stream opened with.
    mutating func picture(atKeyframe dts: Int64, timescale: Int) -> LivePictureConfig? {
        let slack = Int64(Self.toleranceSeconds * Double(timescale))
        let longest = Int64(Self.longestWaitSeconds * Double(timescale))
        if let index = announced.lastIndex(where: { dts >= $0.start - slack && dts <= $0.start + longest }) {
            inEffect = announced[index].picture
            announced.removeSubrange(...index)
        }
        return inEffect
    }
}
