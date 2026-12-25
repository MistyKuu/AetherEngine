import Foundation

struct LiveAudioWish: Equatable, Sendable {
    static let switchesPerTrack = 3

    private(set) var wanted: Int32?
    private(set) var silent: Set<Int32> = []
    private(set) var standIn: Int32?
    private var startedSilent: Set<Int32> = []
    private var asides: Set<Int32> = []
    private var switches: [Int32: Int] = [:]

    var awaited: Int32? { wanted.flatMap { silent.contains($0) ? $0 : nil } }

    static func playable(wanted: Int32, silent: Set<Int32>, bestStream: Int32, tracks: [Int32]) -> Int32 {
        guard silent.contains(wanted) else { return wanted }
        if bestStream >= 0, !silent.contains(bestStream) { return bestStream }
        return tracks.first { !silent.contains($0) } ?? -1
    }

    mutating func marked(_ tracks: [TrackInfo], silent streams: Set<Int32>) -> [TrackInfo] {
        startedSilent.formUnion(streams)
        asides = Set(tracks.filter { $0.isVisualImpaired || $0.isCommentary }.compactMap { Int32(exactly: $0.id) })
        return tracks.map { track in
            var marked = track
            marked.startsSilent = Int32(exactly: track.id).map(startedSilent.contains) ?? false
            return marked
        }
    }

    mutating func opened(silent streams: Set<Int32>) {
        silent = streams
    }

    /// `asked`: the host named the track or it is in a preferred language. A description or a commentary the
    /// session took on its own is nobody's wish, it stands in for an ordinary track that is still silent.
    mutating func loaded(silent streams: Set<Int32>, chosen: Int32, asked: Bool, keepsWish: Bool) {
        silent = streams
        guard !keepsWish || wanted == nil else { return }
        let standsIn = !asked && asides.contains(chosen)
        wanted = chosen >= 0 && !standsIn ? chosen : nil
        if standsIn { standIn = chosen }
    }

    mutating func picked(_ index: Int32) -> Bool {
        wanted = index
        standIn = nil
        return awaited != nil
    }

    mutating func switchesTo(spoken index: Int32, nothingPlays: Bool) -> Bool {
        let wasAwaited = awaited == index
        silent.remove(index)
        let done = switches[index, default: 0]
        guard done < Self.switchesPerTrack else { return false }
        if wasAwaited || relievesAnAside(index) {
            wanted = index
            standIn = nil
        } else if nothingPlays, wanted == nil || awaited != nil, standIn.map(silent.contains) ?? true {
            standIn = index
        } else {
            return false
        }
        switches[index] = done + 1
        return true
    }

    /// An audio description or a commentary that plays only because nothing else spoke gives way to the first
    /// ordinary track, unless somebody asked for it.
    private func relievesAnAside(_ index: Int32) -> Bool {
        guard let standIn, asides.contains(standIn), !asides.contains(index) else { return false }
        return wanted == nil || wanted == standIn
    }
}

extension AetherEngine {

    /// Nil where nobody could act on a track that speaks later: switching to it rebuilds the session on its
    /// URL, and a custom source (the live HLS ingest) has none. Its analysis waits for a silent track as ever.
    func liveAudioReporter(isLive: Bool) -> (@Sendable (LiveAudioReport) -> Void)? {
        guard isLive, !isCustomSource else { return nil }
        let generation = loadGeneration
        return { [weak self] report in
            Task { @MainActor in
                guard let self, self.loadGeneration == generation else { return }
                self.follow(report)
            }
        }
    }

    private func follow(_ report: LiveAudioReport) {
        switch report {
        case .silent(let streams):
            liveAudioWish.opened(silent: streams)
        case .spoke(let index):
            guard liveAudioWish.switchesTo(spoken: index, nothingPlays: activeAudioTrackIndex == nil) else { return }
            EngineLog.emit("[AetherEngine] sound track \(index) speaks now, switching to it", category: .engine)
            if activeAudioTrackIndex == Int(index) { activeAudioTrackIndex = nil }
            let wish = liveAudioWish
            selectAudioTrack(index: Int(index))
            liveAudioWish = wish
        }
    }

    func keepsSoundUntilTrackSpeaks(_ index: Int) -> Bool {
        guard isLive, audioTracks.contains(where: { $0.id == index }), let stream = Int32(exactly: index),
              liveAudioWish.picked(stream) else { return false }
        EngineLog.emit(
            "[AetherEngine] selectAudioTrack(\(index)): the track is silent so far, keeping "
            + "\(activeAudioTrackIndex.map(String.init) ?? "no sound") until it speaks",
            category: .engine)
        return true
    }
}
