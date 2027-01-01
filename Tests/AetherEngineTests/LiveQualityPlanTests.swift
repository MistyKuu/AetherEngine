import Foundation
import Testing
@testable import AetherEngine

/// When a live session leaves a quality that does not keep up, and when it goes back.
@Suite("Live quality plan")
struct LiveQualityPlanTests {

    private let ladder = [800_000, 2_500_000, 5_000_000]

    private func bytes(_ bandwidth: Int, _ seconds: Double) -> Int { Int(Double(bandwidth) * seconds / 8) }

    @Test("a source that sends at playing speed stays, however long")
    func pacedSourceStays() {
        var plan = LiveQualityPlan(bandwidths: ladder, current: 2)
        for _ in 0..<200 {
            let changed1 = plan.arrived(bytes: bytes(5_000_000, 4), seconds: 4, media: 4, together: 1, seamless: true)
            #expect(!changed1)
        }
        #expect(plan.current == 2)
    }

    @Test("it goes down once 1.5 s are lost, to what 70 % of the speed carries")
    func goesDownAtTheDebt() {
        var plan = LiveQualityPlan(bandwidths: ladder, current: 2)
        let changed2 = plan.arrived(bytes: bytes(5_000_000, 4), seconds: 5.25, media: 4, together: 1, seamless: true)
        #expect(!changed2)
        let changed3 = plan.arrived(bytes: bytes(5_000_000, 4), seconds: 4.25, media: 4, together: 1, seamless: true)
        #expect(changed3)
        #expect(plan.current == 1, "4.7 Mbit/s carries 2.5 within 70 %")
        var slow = LiveQualityPlan(bandwidths: ladder, current: 2)
        let changed4 = slow.arrived(bytes: bytes(5_000_000, 4), seconds: 10, media: 4, together: 1, seamless: true)
        #expect(changed4)
        #expect(slow.current == 0, "2 Mbit/s does not")
    }

    @Test("where a change opens the session again, 6 s may be lost first")
    func patienceAcrossASeam() {
        var plan = LiveQualityPlan(bandwidths: ladder, current: 2)
        #expect(plan.allowance(media: 4, together: 1, seamless: false) == 10)
        let late = plan.arrived(bytes: bytes(5_000_000, 4), seconds: 9.75, media: 4, together: 1, seamless: false)
        #expect(!late)
        let recovered = plan.arrived(bytes: bytes(5_000_000, 4), seconds: 1, media: 4, together: 1, seamless: false)
        #expect(!recovered)
        #expect(plan.allowance(media: 4, together: 1, seamless: false) == 7.25)
        let changed = plan.arrived(bytes: bytes(5_000_000, 4), seconds: 7.25, media: 4, together: 1, seamless: false)
        #expect(changed)
    }

    @Test("segments fetched together share the line")
    func sharesTheLine() {
        var plan = LiveQualityPlan(bandwidths: ladder, current: 2)
        let changed5 = plan.arrived(bytes: bytes(5_000_000, 4), seconds: 12, media: 4, together: 3, seamless: true)
        #expect(!changed5)
        #expect(plan.allowance(media: 4, together: 3, seamless: true) == 16.5)
    }

    @Test("a download is given up after its length and what may still be lost, never at the lowest")
    func allowance() {
        var plan = LiveQualityPlan(bandwidths: ladder, current: 2)
        #expect(plan.allowance(media: 4, together: 1, seamless: true) == 5.5)
        _ = plan.arrived(bytes: bytes(5_000_000, 4), seconds: 5, media: 4, together: 1, seamless: true)
        #expect(plan.allowance(media: 4, together: 1, seamless: true) == 4.5)
        plan.gaveUp()
        #expect(plan.current == 1, "half of 5 Mbit/s is 2.5")
        plan.gaveUp()
        #expect(plan.current == 0)
        plan.gaveUp()
        #expect(plan.current == 0)
        #expect(plan.allowance(media: 4, together: 1, seamless: true) == nil)
    }

    @Test("it climbs one step after 30 s with room to spare, and waits twice as long after a climb that failed")
    func climbs() {
        var plan = LiveQualityPlan(bandwidths: ladder, current: 0)
        func segmentsUntilClimb(_ plan: inout LiveQualityPlan) -> Int {
            for count in 1...200 where plan.arrived(
                bytes: bytes(800_000, 5), seconds: 0.2, media: 5, together: 1, seamless: true) { return count }
            return 0
        }
        let segments6 = segmentsUntilClimb(&plan)
        #expect(segments6 == 6)
        #expect(plan.current == 1)
        plan.gaveUp()
        let segments7 = segmentsUntilClimb(&plan)
        #expect(segments7 == 12)
    }

    @Test("it climbs at 1.5 times the next quality and not below, and not where the stream cannot carry it")
    func climbMargin() {
        func climbs(seconds: Double, seamless: Bool) -> Bool {
            var plan = LiveQualityPlan(bandwidths: [1_000_000, 2_000_000], current: 0)
            for _ in 0..<10 where plan.arrived(
                bytes: 375_000, seconds: seconds, media: 5, together: 1, seamless: seamless) { return true }
            return false
        }
        #expect(climbs(seconds: 1, seamless: true), "3 Mbit/s for 2")
        #expect(!climbs(seconds: 1.01, seamless: true))
        #expect(!climbs(seconds: 1, seamless: false))
    }

    @Test("segments fetched together say nothing about climbing")
    func climbsOnSingleSegmentsOnly() {
        var plan = LiveQualityPlan(bandwidths: [1_000_000, 2_000_000], current: 0)
        for _ in 0..<20 {
            let changed = plan.arrived(bytes: 375_000, seconds: 0.5, media: 5, together: 2, seamless: true)
            #expect(!changed)
        }
    }

    @Test("a remembered quality is where the next session starts, for ten minutes")
    func remembers() throws {
        #expect(LiveQualityPlan.start(among: ladder, remembered: nil) == 2)
        #expect(LiveQualityPlan.start(among: ladder, remembered: 2_500_000) == 1)
        #expect(LiveQualityPlan.start(among: ladder, remembered: 2_499_999) == 0)
        #expect(LiveQualityPlan.start(among: ladder, remembered: 1) == 0)
        let memory = LiveQualityMemory()
        let master = try #require(URL(string: "http://127.0.0.1/a.m3u8"))
        let now = Date()
        memory.remember(800_000, for: master, now: now)
        #expect(memory.bandwidth(for: master, now: now.addingTimeInterval(599)) == 800_000)
        #expect(memory.bandwidth(for: master, now: now.addingTimeInterval(600)) == nil)
        memory.remember(800_000, for: master, seconds: LiveQualityMemory.keptForReopenSeconds, now: now)
        #expect(memory.bandwidth(for: master, now: now.addingTimeInterval(59)) == 800_000)
        #expect(memory.bandwidth(for: master, now: now.addingTimeInterval(60)) == nil)
        memory.remember(nil, for: master, now: now)
        #expect(memory.bandwidth(for: master, now: now) == nil)
    }

    @Test("only qualities with the same kind of picture and the same sound group belong together")
    func ladderMembers() throws {
        let master = try #require(URL(string: "http://127.0.0.1/a/master.m3u8"))
        func variant(_ bandwidth: Int, _ uri: String, codecs: String?, group: String? = nil) -> HLSVariant {
            HLSVariant(bandwidth: bandwidth, uri: uri, audioGroupID: group, subtitleGroupID: nil, codecs: codecs,
                       resolution: codecs == "mp4a.40.2" ? nil : "640x360")
        }
        let best = variant(5_000_000, "hi.m3u8", codecs: "avc1.64001f,mp4a.40.2")
        let all = [variant(64_000, "sound.m3u8", codecs: "mp4a.40.2"), best,
                   variant(3_000_000, "hevc.m3u8", codecs: "hvc1.1.6.L93,mp4a.40.2"),
                   variant(900_000, "other.m3u8", codecs: "avc1.42c01f", group: "snd"),
                   variant(850_000, "ac3.m3u8", codecs: "avc1.42c01f,ac-3"),
                   variant(800_000, "lo.m3u8", codecs: "avc1.42c01f,mp4a.40.5")]
        let ladder = try #require(LiveQualityLadder(master: master, variants: all, like: best, remembered: nil))
        #expect(ladder.addresses.map(\.lastPathComponent) == ["lo.m3u8", "hi.m3u8"])
        #expect(ladder.address.lastPathComponent == "hi.m3u8")
        #expect(LiveQualityLadder(master: master, variants: [best], like: best, remembered: nil) == nil)
    }

    @Test("a limit is read at once and never climbed above, and going lower stays allowed")
    func limit() {
        var plan = LiveQualityPlan(bandwidths: [800_000, 2_000_000, 5_000_000], current: 2)
        func climbs(segments: Int) -> Bool {
            (0..<segments).contains { _ in
                plan.arrived(bytes: bytes(50_000_000, 1), seconds: 1, media: 4, together: 1, seamless: true)
            }
        }
        plan.limit(to: 1)
        #expect(plan.current == 1)
        #expect(!climbs(segments: 20))
        plan.gaveUp()
        plan.limit(to: 1)
        #expect(plan.current == 0, "asked again, the same limit changes nothing")
        let back = climbs(segments: 20)
        #expect(back && plan.current == 1)
        plan.limit(to: nil)
        #expect(plan.current == 2)
        plan.limit(to: 9)
        #expect(plan.current == 2)
        plan.limit(to: -1)
        #expect(plan.current == 0)
        plan.stay(at: 2)
        #expect(plan.current == 2)
        plan.limit(to: 0)
        #expect(plan.current == 0, "the limit that could not be followed counts again")
    }

    @Test("the qualities are offered with their size, and not where the master states none")
    func offered() throws {
        let master = try #require(URL(string: "http://h/m.m3u8"))
        let text = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,FRAME-RATE=50.000,CODECS="avc1.64002a,mp4a.40.2"
        hi.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,CODECS="avc1.42c01f,mp4a.40.2"
        lo.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=100000,CODECS="avc1.42c01f,mp4a.40.2"
        unnamed.m3u8
        """
        guard case .master(let parsed) = try HLSPlaylistParser.parse(text) else {
            Issue.record("not a master")
            return
        }
        let variants = parsed.variants
        let ladder = try #require(LiveQualityLadder(master: master, variants: variants, like: variants[0], remembered: nil))
        #expect(ladder.offered == [
            LiveQuality(id: 1, width: 640, height: 360, bandwidth: 800_000, codec: "avc1", frameRate: 0),
            LiveQuality(id: 2, width: 1920, height: 1080, bandwidth: 5_000_000, codec: "avc1", frameRate: 50),
        ])
        #expect(ladder.addresses[1].lastPathComponent == "lo.m3u8")
    }
}
