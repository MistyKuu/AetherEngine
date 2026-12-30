import Testing
@testable import AetherEngine

@Suite("One loss, two streams")
struct LiveLossPairTests {
    @Test("the second stream follows the first at the line of ten seconds", arguments: [(9.96, 10.0), (10.0, 9.96)])
    func followsTheFirst(sound: Double, picture: Double) {
        for videoFirst in [true, false] {
            var pair = LiveLossPair()
            let lengths = videoFirst ? [picture, sound] : [sound, picture]
            let first = pair.closes(seconds: lengths[0], from: 50, isVideo: videoFirst, lineSeconds: 10)
            #expect(first == (lengths[0] >= 10))
            let answer1 = pair.closes(seconds: lengths[1], from: 50.4, isVideo: !videoFirst, lineSeconds: 10)
            #expect(answer1 == first)
        }
    }

    @Test("away from the line, and for another loss, each stream answers alone")
    func answersAlone() {
        var pair = LiveLossPair()
        let answer2 = pair.closes(seconds: 9, from: 50, isVideo: true, lineSeconds: 10)
        #expect(!answer2)
        let answer3 = pair.closes(seconds: 11, from: 50, isVideo: false, lineSeconds: 10)
        #expect(answer3)
        let answer4 = pair.closes(seconds: 9.96, from: 50, isVideo: true, lineSeconds: 10)
        #expect(!answer4)
        let answer5 = pair.closes(seconds: 10, from: 56, isVideo: false, lineSeconds: 10)
        #expect(answer5)
    }
}
