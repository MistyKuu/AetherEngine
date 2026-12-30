import Testing
@testable import AetherEngine

@Suite("Live picture holes")
struct LivePictureHolesTests {
    private static func holes(everySeconds spacing: Double, jump: Double, rebased: Bool = false) -> [Double] {
        var holes = LivePictureHoles()
        var found: [Double] = []
        var time = 100.0
        for index in 0..<40 {
            time += spacing + (index == 20 ? jump : 0)
            if let hole = holes.observe(time, rebased: rebased && index == 20) { found.append(hole) }
        }
        return found
    }

    @Test("a missing segment is one hole of its length")
    func missingSegment() {
        let found = Self.holes(everySeconds: 0.04, jump: 4)
        #expect(found.count == 1)
        #expect(abs((found.first ?? 0) - 4) < 0.001)
    }

    @Test("a jump the timeline was rebased over leaves none")
    func closed() {
        #expect(Self.holes(everySeconds: 0.04, jump: 4, rebased: true).isEmpty)
    }

    @Test("half a second counts, less does not", arguments: [(0.51, 1), (0.49, 0)])
    func shortest(jump: Double, count: Int) {
        #expect(Self.holes(everySeconds: 0.04, jump: jump).count == count)
    }

    @Test("a radio channel with a picture every second has no holes")
    func slowPictures() {
        #expect(Self.holes(everySeconds: 1, jump: 0).isEmpty)
        #expect(Self.holes(everySeconds: 1, jump: 3).isEmpty)
    }
}
