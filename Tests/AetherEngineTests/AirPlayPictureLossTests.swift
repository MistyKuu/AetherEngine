import AVFoundation
import Foundation
import Testing
@testable import AetherEngine

@Suite("The picture leaves the receiver, the sound stays", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct AirPlayPictureLossTests {
    @Test("only a playing, undisturbed session whose receiver still holds the sound is rebuilt, and once")
    func steps() {
        func step(_ loss: HeldPictureLoss = .waiting, external: Bool = false, sound: Bool = true,
                  interrupted: Bool = false, playing: Bool = true) -> AetherEngine.PictureLossStep {
            AetherEngine.pictureLossStep(loss, external: external, receiverKeepsTheSound: sound,
                                         interrupted: interrupted, playing: playing)
        }
        #expect(step() == .rebuild)
        #expect(step(.rebuilt) == .wait)
        #expect(step(interrupted: true) == .wait)
        #expect(step(playing: false) == .wait)
        #expect(step(external: true) == .comeBack)
        #expect(step(external: true, sound: false) == .comeBack)
        #expect(step(sound: false) == .end)
        #expect(step(sound: false, interrupted: true, playing: false) == .end)
    }

    #if os(macOS)
    @Test("another app's sound does not rebuild the session, however long it plays", .enabled(if: Self.hasNetwork))
    func anotherAppsSound() async throws {
        let cast = try await Cast()
        defer { cast.end() }
        try await cast.systemStops()
        cast.pictureLeaves()
        try await Task.sleep(for: .seconds(AetherEngine.pictureLossGraceSeconds + 1))
        #expect(cast.engine.airPlayActive)
        #expect(cast.itemsSinceCast.isEmpty, "\(cast.itemsSinceCast)")
        _ = cast.engine.noteAudioInterruptionEnded()
        cast.engine.settlePictureLossLater()
        cast.pictureComesBack()
        try await Task.sleep(for: .seconds(AetherEngine.pictureLossGraceSeconds + 1))
        #expect(cast.itemsSinceCast.isEmpty, "\(cast.itemsSinceCast)")
        #expect(cast.engine.heldPictureLoss == nil)
    }

    @Test("a picture that is back within the grace costs nothing", .enabled(if: Self.hasNetwork))
    func passing() async throws {
        let cast = try await Cast()
        defer { cast.end() }
        cast.pictureLeaves()
        try await Task.sleep(for: .seconds(1.6))
        cast.pictureComesBack()
        try await Task.sleep(for: .seconds(AetherEngine.pictureLossGraceSeconds + 1))
        #expect(cast.engine.airPlayActive)
        #expect(cast.itemsSinceCast.isEmpty, "\(cast.itemsSinceCast)")
    }

    @Test("a picture that does not come back by itself gets one rebuild, on the receiver's address",
          .enabled(if: Self.hasNetwork))
    func staysAway() async throws {
        let cast = try await Cast()
        defer { cast.end() }
        cast.pictureLeaves()
        try await waitFor { cast.itemsSinceCast.count == 1 }
        try await Task.sleep(for: .seconds(AetherEngine.pictureLossGraceSeconds + 2))
        #expect(cast.itemsSinceCast.count == 1, "\(cast.itemsSinceCast)")
        #expect(cast.itemsSinceCast.first?.host == cast.receiverAddress.host)
        #expect(cast.engine.airPlayActive)
    }

    @Test("an interruption that never reports its end does not keep the picture away from a playing film",
          .enabled(if: Self.hasNetwork))
    func interruptionWithoutAnEnd() async throws {
        let cast = try await Cast()
        defer { cast.end() }
        try await cast.systemStops()
        cast.pictureLeaves()
        try await Task.sleep(for: .seconds(AetherEngine.pictureLossGraceSeconds + 1))
        #expect(cast.itemsSinceCast.isEmpty, "\(cast.itemsSinceCast)")
        cast.engine.play()
        try await waitFor { cast.itemsSinceCast.count == 1 }
        #expect(cast.itemsSinceCast.first?.host == cast.receiverAddress.host)
    }

    @Test("an interruption that ends without a resume leaves the film paused, until the user plays",
          .enabled(if: Self.hasNetwork))
    func endsWithoutAResume() async throws {
        let cast = try await Cast()
        defer { cast.end() }
        try await cast.systemStops()
        cast.pictureLeaves()
        _ = cast.engine.noteAudioInterruptionEnded()
        cast.engine.settlePictureLossLater()
        try await Task.sleep(for: .seconds(AetherEngine.pictureLossGraceSeconds + 1))
        #expect(cast.itemsSinceCast.isEmpty, "\(cast.itemsSinceCast)")
        #expect(cast.engine.currentAVPlayer?.rate == 0)
        cast.engine.play()
        try await waitFor { cast.itemsSinceCast.count == 1 && cast.engine.currentAVPlayer?.rate != 0 }
        #expect(cast.itemsSinceCast.first?.host == cast.receiverAddress.host)
    }

    @Test("the next film starts with nothing held from the one before", .enabled(if: Self.hasNetwork))
    func nextFilm() async throws {
        let cast = try await Cast()
        defer { cast.end() }
        cast.pictureLeaves()
        #expect(cast.engine.heldPictureLoss == .waiting)
        try await cast.loadAgain()
        #expect(cast.engine.heldPictureLoss == nil)
    }

    @Test("a receiver that has shown a picture gets the next title at once, on a new engine too",
          .enabled(if: Self.hasNetwork))
    func nextTitleStartsOnTheReceiver() async throws {
        let cast = try await Cast()
        defer { cast.end() }
        let next = try AetherEngine()
        defer { next.stop() }
        next.volume = 0
        next.receiverKeepsTheSoundForTesting = true
        var items: [URL] = []
        let watch = next.$currentAVPlayerItem.compactMap { ($0?.asset as? AVURLAsset)?.url }
            .removeDuplicates().sink { items.append($0) }
        defer { watch.cancel() }
        _ = try await next.load(url: cast.film, options: LoadOptions())
        next.play()
        try await waitFor { next.currentTime > 0.5 }
        #expect(next.airPlayActive)
        next.playerExternalOverrideForTesting = true
        next.handleExternalPlaybackChange(active: true)
        try await Task.sleep(for: .seconds(AetherEngine.pictureLossGraceSeconds + 1))
        #expect(items.count == 1 && items.first?.host == cast.receiverAddress.host, "\(items)")
        #expect(next.heldPictureLoss == nil)

        next.playerExternalOverrideForTesting = false
        next.receiverKeepsTheSoundForTesting = false
        next.handleExternalPlaybackChange(active: false)
        try await waitFor { items.last?.host == cast.deviceAddress.host }
        #expect(!next.airPlayActive)
    }

    @Test("without a receiver on the route the next title starts on this device", .enabled(if: Self.hasNetwork))
    func nextTitleWithoutAReceiver() async throws {
        let cast = try await Cast()
        defer { cast.end() }
        let next = try AetherEngine()
        defer { next.stop() }
        next.volume = 0
        _ = try await next.load(url: cast.film, options: LoadOptions())
        #expect(!next.airPlayActive)
        try await waitFor { (next.currentAVPlayer?.currentItem?.asset as? AVURLAsset)?.url.host == cast.deviceAddress.host }
    }

    @Test("when the audio route leaves the receiver too, the session goes back to this device", .enabled(if: Self.hasNetwork))
    func reallyOver() async throws {
        let cast = try await Cast()
        defer { cast.end() }
        cast.engine.noteAudioInterruptionBegan()
        cast.pictureLeaves()
        cast.engine.receiverKeepsTheSoundForTesting = false
        cast.engine.pictureLossEndsWithTheRoute()
        #expect(!cast.engine.airPlayActive)
        try await waitFor { cast.itemsSinceCast.last?.host == cast.deviceAddress.host }
    }

    @Test("interlaced H.264 stays on this device, and is routed for a video receiver that is on the route",
          .enabled(if: Self.hasNetwork))
    func interlaced() async throws {
        let bytes = try #require(Data(base64Encoded: Issue232InterlaceProbeTests.interlacedBase64,
                                      options: .ignoreUnknownCharacters))
        let film = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        try bytes.write(to: film)
        defer { try? FileManager.default.removeItem(at: film) }
        let engine = try AetherEngine()
        defer { engine.stop() }
        engine.volume = 0
        _ = try await engine.load(url: film, options: LoadOptions())
        #expect(engine.playbackBackend == .software)
        #expect(engine.interlaceHoldsSoftwarePath)

        engine.receiverKeepsTheSoundForTesting = true
        _ = try await engine.load(url: film, options: LoadOptions())
        #expect(engine.playbackBackend == .software, "a speaker: the picture stays here")

        engine.setAirPlayReceiverShowsVideo(true)
        _ = try await engine.load(url: film, options: LoadOptions())
        #expect(engine.interlaceRouteReceiverAtLoad == true, "the native route, unless no decoder takes 64x64")
        #expect(!engine.interlaceHoldsSoftwarePath)
    }

    nonisolated private static let hasNetwork = HLSLocalServer.localActiveIPAddress() != nil

    /// A film that a receiver has taken over, with the items the player was handed from then on.
    @MainActor
    private final class Cast {
        let engine: AetherEngine
        let film: URL
        let deviceAddress: URL
        private(set) var receiverAddress: URL
        private(set) var itemsSinceCast: [URL] = []
        private var watch: Any?

        init() async throws {
            film = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).ts")
            try LongGOPTransportStreamFixture.data().write(to: film)
            engine = try AetherEngine()
            engine.volume = 0
            _ = try await engine.load(url: film, options: LoadOptions())
            engine.play()
            let engine = engine
            try await waitFor { engine.currentTime > 0.5 }
            deviceAddress = try #require(Self.address(engine))
            receiverAddress = deviceAddress
            engine.playerExternalOverrideForTesting = true
            engine.receiverKeepsTheSoundForTesting = true
            engine.handleExternalPlaybackChange(active: true)
            try await Task.sleep(for: .seconds(AetherEngine.airPlayItemSwapSettleSeconds + 0.5))
            receiverAddress = try #require(Self.address(engine))
            #expect(receiverAddress.host != deviceAddress.host)
            watch = engine.$currentAVPlayerItem.compactMap { ($0?.asset as? AVURLAsset)?.url }
                .removeDuplicates().dropFirst().sink { [weak self] url in self?.itemsSinceCast.append(url) }
        }

        func loadAgain() async throws {
            _ = try await engine.load(url: film, options: LoadOptions())
        }

        func end() {
            engine.stop()
            try? FileManager.default.removeItem(at: film)
        }

        /// The system stops the player for another app. The intent to play outlives that, unlike a pause.
        func systemStops() async throws {
            let host = try #require(engine.nativeHost)
            engine.noteAudioInterruptionBegan()
            host.avPlayer.pause()
            try await waitFor { !host.playIntent }
            host.playIntent = true
        }

        func pictureLeaves() {
            engine.playerExternalOverrideForTesting = false
            engine.handleExternalPlaybackChange(active: false)
        }

        func pictureComesBack() {
            engine.playerExternalOverrideForTesting = true
            engine.handleExternalPlaybackChange(active: true)
        }

        private static func address(_ engine: AetherEngine) -> URL? {
            (engine.currentAVPlayer?.currentItem?.asset as? AVURLAsset)?.url
        }
    }
    #endif
}
