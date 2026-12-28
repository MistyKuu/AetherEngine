import Foundation
import Testing
@testable import AetherEngine

struct SourceOpenPolicyTests {
    @Test func invalidBudgetsUseDefaults() {
        for value in [Double.nan, .infinity, -.infinity, -1, 0] {
            #expect(SourceOpenPolicy(firstByteTimeout: value, sizeProbeTimeout: value) == .init())
        }
        #expect(SourceOpenPolicy(firstByteTimeout: 999, sizeProbeTimeout: 999)
            == .init(firstByteTimeout: 120, sizeProbeTimeout: 120))
    }

    @Test func policiesSurviveProfileCopiesAndReopens() {
        let policy = SourceOpenPolicy(firstByteTimeout: 5, sizeProbeTimeout: 8)
        let options = LoadOptions(sourceOpenPolicy: policy)
        #expect(options.sourceOpenPolicy == policy)
        let profile = DemuxerOpenProfile.playback.withSourceOpenPolicy(policy)
            .withHeldSourceConnection(true).withProbeBudget(probesize: 100, maxAnalyzeDuration: 100)
        #expect(profile.sourceOpenPolicy == policy)
    }

    @Test func aLiveSourceWaitsAsLongAsTheHostAsksAndNeverLessThanTheDefault() {
        #expect(SourceOpenPolicy().firstByteBudget(isLive: true) == 15)
        #expect(SourceOpenPolicy(firstByteTimeout: 45).firstByteBudget(isLive: true) == 45)
        #expect(SourceOpenPolicy(firstByteTimeout: 5).firstByteBudget(isLive: true) == 15)
        #expect(SourceOpenPolicy(firstByteTimeout: 5).firstByteBudget(isLive: false) == 5)
    }

    @Test func aLiveReopenWaitsTheDefaultHoweverLongTheFirstOpenMay() {
        let session = HLSVideoEngine(url: URL(string: "http://127.0.0.1:9/live.ts")!,
                                     sourceOpenPolicy: .init(firstByteTimeout: 45, sizeProbeTimeout: 8))
        #expect(session.openProfile.sourceOpenPolicy.firstByteBudget(isLive: true) == 45)
        #expect(session.liveReopenProfile.sourceOpenPolicy == .init(firstByteTimeout: 15, sizeProbeTimeout: 8))
    }

    @Test(.timeLimit(.minutes(3)))
    func aLiveOpenKeepsItsOneConnectionThroughASilenceLongerThanTheStallThreshold() throws {
        let serverMaybe = ThrottledOriginServer(totalSize: 4 << 20, firstByteDelayUs: { _ in 17_000_000 })
        let server = try #require(serverMaybe)
        defer { server.stop() }
        let reader = AVIOReader(url: URL(string: "http://127.0.0.1:\(server.port)/live.ts")!, isLive: true,
                                connStallTimeout: 3, sourceOpenPolicy: .init(firstByteTimeout: 45))
        defer { reader.markClosed(); reader.close() }
        let began = Date()
        try reader.open()
        #expect(Date().timeIntervalSince(began) > 16.5)
        #expect(server.requestLog.count == 1)
    }
}
