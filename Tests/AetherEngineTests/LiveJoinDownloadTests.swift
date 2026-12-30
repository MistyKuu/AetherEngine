import Testing
@testable import AetherEngine

@Suite("Live HLS join: when the first list goes out while its segment still arrives")
struct LiveJoinDownloadTests {
    private static func holds(listed: Double, target: Int, segment: Double, elapsed: Double, sinceEnd: Double? = nil) -> Bool {
        LiveJoinDownload.holdsFirstList(
            listedSeconds: listed, targetDuration: target,
            progress: .init(segmentSeconds: segment, elapsed: elapsed, sinceEnd: sinceEnd))
    }

    @Test("4 s of a 10 s segment do not last until AVPlayer reads again, however fast the line")
    func tenSecondSegments() {
        #expect(Self.holds(listed: 4, target: 10, segment: 10, elapsed: 0.1))
        #expect(Self.holds(listed: 5.49, target: 10, segment: 10, elapsed: 0.1))
        #expect(!Self.holds(listed: 5.5, target: 10, segment: 10, elapsed: 0.1))
        #expect(!Self.holds(listed: 6, target: 10, segment: 10, elapsed: 0.1))
    }

    @Test("4 s of a 6 s segment do, and a normal line starts at once")
    func sixSecondSegments() {
        #expect(!Self.holds(listed: 4, target: 6, segment: 6, elapsed: 0.2))
        #expect(!Self.holds(listed: 4, target: 6, segment: 6, elapsed: 1.4))
    }

    @Test("a line that brings the next segment only after the second reading waits")
    func slowLine() {
        // 4 s in 1.5 s: 2.25 s a segment, the next one whole at 4.5 s, which is when AVPlayer reads again.
        #expect(!Self.holds(listed: 4, target: 6, segment: 6, elapsed: 1.5))
        #expect(Self.holds(listed: 4, target: 6, segment: 6, elapsed: 1.51))
        #expect(Self.holds(listed: 4, target: 6, segment: 6, elapsed: 4))
        #expect(!Self.holds(listed: 6, target: 10, segment: 10, elapsed: 2))
        #expect(Self.holds(listed: 6, target: 10, segment: 10, elapsed: 2.5))
        #expect(!Self.holds(listed: 8, target: 10, segment: 10, elapsed: 3.3))
    }

    @Test("the wait ends with the segment, and gives the cutter a moment for its last cuts")
    func wholeSegment() {
        #expect(!Self.holds(listed: 4, target: 6, segment: 6, elapsed: 4.75, sinceEnd: 0))
        #expect(Self.holds(listed: 4, target: 10, segment: 10, elapsed: 0.3, sinceEnd: 0.19))
        #expect(!Self.holds(listed: 4, target: 10, segment: 10, elapsed: 0.3, sinceEnd: 0.2))
        #expect(!Self.holds(listed: 6, target: 10, segment: 10, elapsed: 0.3, sinceEnd: 0))
    }

    @Test("a segment that was not read as it arrives has nothing to wait for, and an end counts once")
    func progress() {
        let download = LiveJoinDownload()
        #expect(download.progress == nil)
        download.ended()
        #expect(download.progress == nil)
        download.began(segmentSeconds: 6)
        #expect(download.progress?.segmentSeconds == 6)
        #expect(download.progress?.sinceEnd == nil)
        download.ended()
        #expect(download.progress?.sinceEnd != nil)
    }
}
