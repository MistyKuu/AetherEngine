import Foundation

/// One quality of a live master the engine reads itself. `id` names it to `AetherEngine.limitLiveQuality`.
public struct LiveQuality: Equatable, Sendable, Identifiable {
    public let id: Int
    public let width: Int
    public let height: Int
    /// Peak bandwidth in bits a second, as the master states it.
    public let bandwidth: Int
    /// Four characters such as `avc1`, empty when the master does not say.
    public let codec: String
    public let frameRate: Double
}

/// Which quality of a live master the ingest reads, decided from how fast its segments arrive.
///
/// A segment that takes longer than it plays eats into what the session holds. The debt is what was lost that
/// way since the last change. A source that sends every segment at playing speed keeps up at any quality, so
/// taking as long as it plays is never a reason to go down.
struct LiveQualityPlan: Equatable, Sendable {
    static let allowedDebtSeconds = 1.5
    /// Where a change ends the stream and the session opens again, one late segment is left to the reserve.
    static let allowedDebtAcrossSeamSeconds = 6.0
    /// The share of the measured speed a lower quality may ask for.
    static let safeShare = 0.7
    static let climbMargin = 1.5
    static let climbSamples = 3
    static let firstClimbSeconds = 30.0
    static let longestClimbSeconds = 480.0

    /// Peak bandwidths, lowest first.
    let bandwidths: [Int]
    private(set) var current: Int
    /// The best quality it may read, the highest until a host asks for less.
    private(set) var ceiling: Int
    private var debt = 0.0
    private var playedHere = 0.0
    private var fastInARow = 0
    private var climbAfter = Self.firstClimbSeconds
    private var climbedHere = false

    init(bandwidths: [Int], current: Int) {
        self.bandwidths = bandwidths
        self.current = min(max(0, current), max(0, bandwidths.count - 1))
        ceiling = max(0, bandwidths.count - 1)
    }

    /// Reads `index` from the next segment on and nothing above it, all of them with nil. Going lower when the line
    /// does not carry it stays allowed.
    mutating func limit(to index: Int?) {
        let wanted = min(max(0, index ?? bandwidths.count - 1), max(0, bandwidths.count - 1))
        guard wanted != ceiling else { return }
        ceiling = wanted
        move(to: wanted)
        climbedHere = false
    }

    /// Back to a quality that was left, when the change could not be made. A limit asked for meanwhile counts again
    /// the next time it is passed in.
    mutating func stay(at index: Int) {
        ceiling = max(0, bandwidths.count - 1)
        move(to: index)
        climbedHere = false
    }

    /// The highest quality at or below a remembered bandwidth, the lowest when all are above it.
    static func start(among bandwidths: [Int], remembered: Int?) -> Int {
        guard let remembered else { return max(0, bandwidths.count - 1) }
        return bandwidths.lastIndex { $0 <= remembered } ?? 0
    }

    /// How long a segment may take before its download is given up for a lower quality. Nil at the lowest.
    func allowance(media: Double, together: Int, seamless: Bool) -> Double? {
        guard current > 0, media > 0 else { return nil }
        return (media + Self.allowedDebt(seamless: seamless) - debt) * Double(max(1, together))
    }

    private static func allowedDebt(seamless: Bool) -> Double {
        seamless ? allowedDebtSeconds : allowedDebtAcrossSeamSeconds
    }

    /// A segment that arrived whole. True when the quality changed. Only a change that stays inside the stream
    /// (`seamless`) is worth climbing for.
    mutating func arrived(bytes: Int, seconds: Double, media: Double, together: Int, seamless: Bool) -> Bool {
        guard bytes > 0, seconds > 0, media > 0 else { return false }
        let share = Double(max(1, together))
        let speed = Double(bytes) * 8 / seconds * share
        debt = max(0, debt + seconds / share - media)
        playedHere += media
        if debt >= Self.allowedDebt(seamless: seamless), current > 0 {
            goDown(to: bandwidths[..<current].lastIndex { Double($0) <= speed * Self.safeShare } ?? 0)
            return true
        }
        guard seamless, together == 1, current < ceiling else { return false }
        fastInARow = speed >= Double(bandwidths[current + 1]) * Self.climbMargin ? fastInARow + 1 : 0
        guard fastInARow >= Self.climbSamples, playedHere >= climbAfter else { return false }
        move(to: current + 1)
        climbedHere = true
        return true
    }

    /// A segment given up after its allowance. The speed is unknown, only that it is well below this quality.
    mutating func gaveUp() {
        guard current > 0 else { return }
        goDown(to: bandwidths[..<current].lastIndex { $0 <= bandwidths[current] / 2 } ?? 0)
    }

    private mutating func goDown(to index: Int) {
        if climbedHere { climbAfter = min(climbAfter * 2, Self.longestClimbSeconds) }
        move(to: index)
        climbedHere = false
    }

    private mutating func move(to index: Int) {
        current = index
        debt = 0
        playedHere = 0
        fastInARow = 0
    }
}

/// The qualities of one master with their addresses, for the ingest task alone.
struct LiveQualityLadder {
    let addresses: [URL]
    /// The qualities with a stated size. Their `id` is the place in `addresses`.
    let offered: [LiveQuality]
    var plan: LiveQualityPlan

    var address: URL { addresses[plan.current] }

    /// Only qualities that go with the picked one: the same sound group and the same kind of picture and sound.
    init?(master: URL, variants: [HLSVariant], like best: HLSVariant, remembered: Int?) {
        let rungs = variants
            .filter { $0.audioGroupID == best.audioGroupID && $0.pictureCodec == best.pictureCodec
                && $0.soundCodec == best.soundCodec
                && $0.hasPicture == best.hasPicture }
            .compactMap { variant in
                HLSPlaylistParser.resolve(uri: variant.uri, against: master).map { (variant, $0) }
            }
            .sorted { $0.0.bandwidth < $1.0.bandwidth }
        guard rungs.count > 1 else { return nil }
        addresses = rungs.map(\.1)
        offered = rungs.enumerated().compactMap { index, rung in
            rung.0.size.map {
                LiveQuality(id: index, width: $0.width, height: $0.height, bandwidth: rung.0.bandwidth,
                            codec: rung.0.pictureCodec ?? "", frameRate: rung.0.frameRate ?? 0)
            }
        }
        let bandwidths = rungs.map(\.0.bandwidth)
        plan = LiveQualityPlan(bandwidths: bandwidths,
                               current: LiveQualityPlan.start(among: bandwidths, remembered: remembered))
    }
}

/// The quality a master was last read at after it had to go down. A change that cannot be made inside the stream
/// ends it, and whoever opens the master next starts there instead of at the top. A stream that carries an init
/// section cannot climb either, so its quality is kept only until the session has been opened again. Anyone who
/// comes back to it later starts at the top.
final class LiveQualityMemory: @unchecked Sendable {
    static let shared = LiveQualityMemory()
    static let keptSeconds = 600.0
    static let keptForReopenSeconds = 60.0
    private static let capacity = 32

    private let lock = NSLock()
    private var kept: [URL: (bandwidth: Int, until: Date)] = [:]

    func remember(_ bandwidth: Int?, for master: URL, seconds: Double = keptSeconds, now: Date = Date()) {
        lock.withLock {
            kept[master] = bandwidth.map { ($0, now.addingTimeInterval(seconds)) }
            guard kept.count > Self.capacity, let oldest = kept.min(by: { $0.value.until < $1.value.until }) else { return }
            kept[oldest.key] = nil
        }
    }

    func bandwidth(for master: URL, now: Date = Date()) -> Int? {
        lock.withLock {
            guard let entry = kept[master], now < entry.until else { return nil }
            return entry.bandwidth
        }
    }
}
