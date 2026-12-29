import Testing
import Foundation
import AetherLibavcodec
import AetherLibavformat
@testable import AetherEngine

@Suite("The quarter turn a file declares")
struct VideoTurnSignalTests {

    private static let one: Int32 = 0x0001_0000

    @Test("a turned film is drawn by the engine only where AVPlayer leaves it on its side", arguments: [90, 180, 270])
    func drawnHere(_ turn: Int) {
        func route(_ turn: Int?, avPlayer: Bool = false, receiver: Bool = false, cannot: Bool = false) -> (drawnByEngine: Bool, receiverAtLoad: Bool)? {
            VideoTurnSignal.route(turn: turn, isDoneByAVPlayerInHLS: avPlayer, receiverShowsVideo: receiver, cannotBeDrawn: cannot)
        }
        #expect(route(turn)?.drawnByEngine == true)
        #expect(route(nil) == nil)
        #expect(route(turn, avPlayer: true) == nil)
        #expect(route(turn, cannot: true) == nil)
    }

    @Test("a receiver that shows the video gets the film, and the film follows it there and back")
    func followsTheReceiver() throws {
        for (atLoad, now) in [(false, true), (true, false)] {
            let route = try #require(VideoTurnSignal.route(
                turn: 90, isDoneByAVPlayerInHLS: false, receiverShowsVideo: atLoad, cannotBeDrawn: false))
            #expect(route.drawnByEngine == !atLoad)
            #expect(AetherEngine.interlaceRouteNeedsReload(
                receiverAtLoad: route.receiverAtLoad, receiverNow: now, sessionSettled: true, reopensAtPosition: true))
            #expect(!AetherEngine.interlaceRouteNeedsReload(
                receiverAtLoad: route.receiverAtLoad, receiverNow: atLoad, sessionSettled: true, reopensAtPosition: true))
        }
    }

    /// 64x48 H.264, five pictures, with the matrix of its track header replaced per case.
    private static let film = Data(base64Encoded: """
    AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAANTbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAAMgAAQAAAQAAAAAAAAAAAA\
    AAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAqJ0cmFrAAAAXHRraGQA\
    AAADAAAAAAAAAAAAAAABAAAAAAAAAMgAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAEAAAAAwAA\
    AAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAADIAAAEAAABAAAAAAIabWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAAAyAAAACgBVxAAAAAAALWhk\
    bHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAABxW1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZW\
    YAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAYVzdGJsAAAAwXN0c2QAAAAAAAAAAQAAALFhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAEAAMABI\
    AAAASAAAAAAAAAABDExhdmMgbGlieDI2NAAAAAAAAAAAAAAAAAAAAAAAAAAAGP//AAAAN2F2Y0MBZAAK/+EAGWdkAAqscgREewEQAAADABAAAA\
    MDIPEiWEYBAAdo6EOBNLIs/fj4AAAAABBwYXNwAAAAAQAAAAEAAAAUYnRydAAAAAAAAJZ4AAAAAAAAABhzdHRzAAAAAAAAAAEAAAAFAAACAAAA\
    ABRzdHNzAAAAAAAAAAEAAAABAAAAOGN0dHMAAAAAAAAABQAAAAEAAAQAAAAAAQAACgAAAAABAAAEAAAAAAEAAAAAAAAAAQAAAgAAAAAcc3RzYw\
    AAAAAAAAABAAAAAQAAAAUAAAABAAAAKHN0c3oAAAAAAAAAAAAAAAUAAAOOAAAAEAAAAA0AAAAMAAAADAAAABRzdGNvAAAAAAAAAAEAAAODAAAA\
    PXVkdGEAAAA1bWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAbWRpcmFwcGwAAAAAAAAAAAAAAAAIaWxzdAAAAAhmcmVlAAADy21kYXQAAAKwBgX//6\
    zcRem95tlIt5Ys2CDZI+7veDI2NCAtIGNvcmUgMTY1IHIzMjIzIDA0ODBjYjAgLSBILjI2NC9NUEVHLTQgQVZDIGNvZGVjIC0gQ29weWxlZnQg\
    MjAwMy0yMDI1IC0gaHR0cDovL3d3dy52aWRlb2xhbi5vcmcveDI2NC5odG1sIC0gb3B0aW9uczogY2FiYWM9MSByZWY9MTYgZGVibG9jaz0xOj\
    A6MCBhbmFseXNlPTB4MzoweDEzMyBtZT11bWggc3VibWU9MTAgcHN5PTEgcHN5X3JkPTEuMDA6MC4wMCBtaXhlZF9yZWY9MSBtZV9yYW5nZT0y\
    NCBjaHJvbWFfbWU9MSB0cmVsbGlzPTIgOHg4ZGN0PTEgY3FtPTAgZGVhZHpvbmU9MjEsMTEgZmFzdF9wc2tpcD0xIGNocm9tYV9xcF9vZmZzZX\
    Q9LTIgdGhyZWFkcz0xIGxvb2thaGVhZF90aHJlYWRzPTEgc2xpY2VkX3RocmVhZHM9MCBucj0wIGRlY2ltYXRlPTEgaW50ZXJsYWNlZD0wIGJs\
    dXJheV9jb21wYXQ9MCBjb25zdHJhaW5lZF9pbnRyYT0wIGJmcmFtZXM9OCBiX3B5cmFtaWQ9MiBiX2FkYXB0PTIgYl9iaWFzPTAgZGlyZWN0PT\
    Mgd2VpZ2h0Yj0xIG9wZW5fZ29wPTAgd2VpZ2h0cD0yIGtleWludD0yNTAga2V5aW50X21pbj0yNSBzY2VuZWN1dD00MCBpbnRyYV9yZWZyZXNo\
    PTAgcmNfbG9va2FoZWFkPTYwIHJjPWNyZiBtYnRyZWU9MSBjcmY9NDUuMCBxY29tcD0wLjYwIHFwbWluPTAgcXBtYXg9NjkgcXBzdGVwPTQgaX\
    BfcmF0aW89MS40MCBhcT0xOjEuMDAAgAAAANZliIEADP9d4hWJU80CjtZBSZhJVdRTJ3eUDRuv+un3uh/XJf2f+M2oD4h4WMEz8lbemHz5XM5j\
    MDwD/aM7WPZg6wVWsYRCtdLbepvKv5acLgs6Xqv13LJaFBuwOrmzhEhF8OS29GY4eQ5GWoKjLbUUUQuM3Cg4+ena9sl7Gndvs82uEdZWutpWo9\
    oeZp8ert8+6r77ikyvFNtuW2+///3TkVXEeaVyEH3XKvu7mh7Muq7zOGWVjWNCmC5P2fESS7Fe+hSGFn/lIjpDo/zCUftxNjB5tqvBAAAADEGa\
    CI2Iz/nRDy5BmAAAAAlBnhBHEZ/84PEAAAAIAZ4YJojPu4AAAAAIAZ4YbUjPu4E=
    """) ?? Data()

    private static func film(turnedBy matrix: [Int32]) throws -> URL {
        var file = film
        let header = try #require(file.range(of: Data("tkhd".utf8)))
        let start = header.upperBound + 40
        let bytes = matrix.flatMap { value in withUnsafeBytes(of: value.bigEndian) { Array($0) } }
        file.replaceSubrange(start..<(start + 36), with: bytes)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("turned-\(UUID().uuidString).mp4")
        try file.write(to: url)
        return url
    }

    private static func matrix(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32) -> [Int32] {
        [a, b, 0, c, d, 0, 0, 0, 0x4000_0000]
    }

    private static func readTurn(_ matrix: [Int32]) throws -> Int? {
        let url = try film(turnedBy: matrix)
        defer { try? FileManager.default.removeItem(at: url) }
        let demuxer = Demuxer()
        try demuxer.open(url: url)
        defer { demuxer.close() }
        let stream = try #require(demuxer.stream(at: demuxer.videoStreamIndex))
        #expect(stream.pointee.codecpar.pointee.width == 64)
        return VideoTurnSignal.quarterTurn(stream.pointee.codecpar)
    }

    @Test("a film turned by 90, 180 and 270 degrees says so, clockwise")
    func turned() throws {
        #expect(try Self.readTurn(Self.matrix(0, Self.one, -Self.one, 0)) == 90)
        #expect(try Self.readTurn(Self.matrix(-Self.one, 0, 0, -Self.one)) == 180)
        #expect(try Self.readTurn(Self.matrix(0, -Self.one, Self.one, 0)) == 270)
    }

    @Test("an ordinary film says nothing")
    func upright() throws {
        #expect(try Self.readTurn(Self.matrix(Self.one, 0, 0, Self.one)) == nil)
    }

    @Test("a mirrored picture, an odd angle and an empty matrix say nothing")
    func unreadable() throws {
        #expect(try Self.readTurn(Self.matrix(-Self.one, 0, 0, Self.one)) == nil)
        #expect(try Self.readTurn(Self.matrix(46341, 46341, -46341, 46341)) == nil)
        #expect(VideoTurnSignal.quarterTurn(matrix: Self.matrix(0, 0, 0, 0)) == nil)
        #expect(VideoTurnSignal.quarterTurn(matrix: []) == nil)
    }

    @Test("a turn within one degree of a quarter is that quarter, past it nothing")
    func tolerance() {
        func turned(_ degrees: Double) -> Int? {
            let a = Int32(cos(degrees * .pi / 180) * 65536), b = Int32(sin(degrees * .pi / 180) * 65536)
            return VideoTurnSignal.quarterTurn(matrix: Self.matrix(a, b, -b, a))
        }
        #expect(turned(90.9) == 90)
        #expect(turned(88) == nil)
        #expect(turned(270.9) == 270)
        #expect(turned(359.5) == nil)
    }

    @Test("the engine publishes the turn with the load, before a picture, and forgets it with the session")
    @MainActor
    func published() async throws {
        let url = try Self.film(turnedBy: Self.matrix(0, Self.one, -Self.one, 0))
        defer { try? FileManager.default.removeItem(at: url) }
        let engine = try AetherEngine()
        #expect(engine.sourceVideoTurn == nil)
        try? await engine.load(url: url)
        #expect(engine.sourceVideoTurn == 90)
        engine.stop()
        #expect(engine.sourceVideoTurn == nil)
    }
}
