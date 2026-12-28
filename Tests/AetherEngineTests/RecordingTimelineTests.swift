import Testing
@testable import AetherEngine

@Suite("A recording keeps one timeline when the source starts its clock again")
struct RecordingTimelineTests {
    private let wrap = RecordingTimeline.wrapSeconds

    private func written(_ timeline: inout RecordingTimeline, _ stream: Int32, _ raw: Double) -> Double? {
        timeline.offset(stream: stream, raw: raw).map { ((raw + $0) * 1000).rounded() / 1000 }
    }

    private func afterFirstProgram(soundEnds: Double) -> RecordingTimeline {
        var timeline = RecordingTimeline(picture: 0)
        for step in 0...250 { _ = timeline.offset(stream: 0, raw: 91 + Double(step) * 0.04) }
        for step in 0...Int((soundEnds - 91) / 0.02) { _ = timeline.offset(stream: 1, raw: 91 + Double(step) * 0.02) }
        return timeline
    }

    @Test("a restart lifted by one wrap, then the lift taken back")
    func liftAndBack() {
        var timeline = afterFirstProgram(soundEnds: 101)
        #expect(written(&timeline, 0, wrap + 1.4) == 101.04)
        #expect(written(&timeline, 1, wrap + 1.42) == 101.06)
        #expect(written(&timeline, 0, wrap + 1.44) == 101.08)
        #expect(written(&timeline, 0, 1.4) == 101.12)
        #expect(written(&timeline, 1, 1.42) == 101.14)
    }

    @Test("sound that reads one wrap away from the picture belongs to it")
    func apart() {
        var timeline = afterFirstProgram(soundEnds: 101)
        #expect(written(&timeline, 0, wrap + 1.4) == 101.04)
        #expect(written(&timeline, 1, 1.42) == 101.06)
    }

    @Test("sound that crosses first is put right when the picture follows")
    func soundFirst() {
        var timeline = afterFirstProgram(soundEnds: 99)
        #expect(written(&timeline, 1, wrap + 1.4) == 99.02)
        #expect(written(&timeline, 0, wrap + 1.4) == 101.04)
        #expect(written(&timeline, 1, wrap + 1.42) == 101.06)
    }

    @Test("sound that outlasts its picture covers the start of the next sound")
    func tail() {
        var timeline = afterFirstProgram(soundEnds: 102)
        #expect(written(&timeline, 0, wrap + 1.4) == 101.04)
        #expect(written(&timeline, 1, wrap + 1.42) == nil)
        #expect(written(&timeline, 1, wrap + 2.38) == 102.02)
    }

    @Test("a step below the limits is the source's own, at the limits it is a new program")
    func limits() {
        var small = afterFirstProgram(soundEnds: 101)
        #expect(written(&small, 0, 110.96) == 110.96)
        var forward = afterFirstProgram(soundEnds: 101)
        #expect(written(&forward, 0, 111) == 101.04)
        var back = afterFirstProgram(soundEnds: 101)
        #expect(written(&back, 0, 99.5) == 101.04)
    }

    @Test("a picture that is missing while the sound goes on leaves a hole and no step")
    func holeInPicture() {
        var timeline = afterFirstProgram(soundEnds: 112)
        #expect(written(&timeline, 0, 113) == 113)
        #expect(written(&timeline, 1, 112.02) == 112.02)
        #expect(written(&timeline, 0, 113.04) == 113.04)
        #expect(written(&timeline, 0, wrap + 1.4) == 113.08)
        #expect(written(&timeline, 1, wrap + 1.42) == 113.1)
    }

    @Test("sound that crossed a step first is no sign of a hole")
    func soundFirstForward() {
        var timeline = afterFirstProgram(soundEnds: 101)
        #expect(written(&timeline, 1, 201) == 101.02)
        #expect(written(&timeline, 0, 201) == 101.04)
    }
}
