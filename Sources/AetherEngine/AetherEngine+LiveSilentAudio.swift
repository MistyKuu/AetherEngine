import Foundation

struct LiveAudioWish: Equatable, Sendable {
    static let switchesPerTrack = 3

    private(set) var wanted: Int32?
    private(set) var silent: Set<Int32> = []
    private var switches: [Int32: Int] = [:]

    var awaited: Int32? { wanted.flatMap { silent.contains($0) ? $0 : nil } }

    static func playable(wanted: Int32, silent: Set<Int32>, bestStream: Int32, tracks: [Int32]) -> Int32 {
        guard silent.contains(wanted) else { return wanted }
        if bestStream >= 0, !silent.contains(bestStream) { return bestStream }
        return tracks.first { !silent.contains($0) } ?? -1
    }

    mutating func opened(silent streams: Set<Int32>) {
        silent = streams
    }

    mutating func loaded(silent streams: Set<Int32>, chosen: Int32, keepsWish: Bool) {
        silent = streams
        guard !keepsWish || wanted == nil else { return }
        wanted = chosen >= 0 ? chosen : streams.min()
    }

    mutating func picked(_ index: Int32) -> Bool {
        wanted = index
        return awaited != nil
    }

    mutating func switchesTo(spoken index: Int32) -> Bool {
        let wasAwaited = awaited == index
        silent.remove(index)
        let done = switches[index, default: 0]
        guard wasAwaited, done < Self.switchesPerTrack else { return false }
        switches[index] = done + 1
        return true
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
            guard liveAudioWish.switchesTo(spoken: index) else { return }
            EngineLog.emit("[AetherEngine] the awaited sound track \(index) speaks now, switching to it",
                           category: .engine)
            if activeAudioTrackIndex == Int(index) { activeAudioTrackIndex = nil }
            selectAudioTrack(index: Int(index))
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
