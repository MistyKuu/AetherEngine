import Foundation
import Testing
@testable import AetherEngine

/// An account with one connection counts a closed one for some 15 s. Playback used to close its working connection
/// for the Cues at the end of a Matroska film and then waited 36 s for a new one.
@Suite("Matroska index beside the held connection", .serialized, .offCooperativePool)
struct MatroskaIndexBesideHeldConnectionTests {
    private static let total: Int64 = 64 * 1024 * 1024
    private static let index = total - 6 * 1024
    private static let matroska: [UInt8] = [0x1A, 0x45, 0xDF, 0xA3]

    private func opened(_ server: ThrottledOriginServer, refusedBefore: Bool, limit: Int? = 1, spare: Bool = false,
                        stallTimeout: TimeInterval = 20) throws -> (AVIOReader, URL) {
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/film.mkv"))
        OriginRequestBudget.shared.setHostLimit(limit, hasSpareConnections: spare, for: url)
        if refusedBefore { OriginRequestBudget.shared.noteRefusalWitnessed(for: url) }
        let reader = AVIOReader(url: url, connStallTimeout: stallTimeout, heldConnection: true, backoffScale: 0.05)
        try reader.open()
        #expect(read(reader, at: 0) > 0)
        reader.markOpenPhaseFinished()
        reader.beginIndexPass()
        return (reader, url)
    }

    private func read(_ reader: AVIOReader, at offset: Int64) -> Int {
        guard reader.seek(offset: offset, whence: Int32(SEEK_SET)) == offset else { return -1 }
        var bytes = [UInt8](repeating: 0, count: 4096)
        return Int(bytes.withUnsafeMutableBufferPointer { reader.read(into: $0.baseAddress!, size: 4096) })
    }

    @Test("on an origin that refused before, the index comes without closing the connection", .timeLimit(.minutes(1)))
    func indexBesideTheConnection() throws {
        let server = try #require(ThrottledOriginServer(totalSize: Self.total, patternedBody: true, head: Self.matroska))
        defer { server.stop() }
        let (reader, url) = try opened(server, refusedBefore: true)
        defer { reader.markClosed(); reader.close(); OriginRequestBudget.shared.setHostLimit(nil, for: url) }
        #expect(read(reader, at: Self.index) == 4096)
        #expect(read(reader, at: 4096) > 0)
        #expect(reader.hasLiveConnectionForTesting)
        #expect(server.requestedRanges.filter { $0.end == nil }.map(\.start) == [0], "\(server.requestedRanges)")
        #expect(server.peakConcurrentRequests == 2)
    }

    @Test("a refused index leaves the connection alone and playback goes on", .timeLimit(.minutes(1)))
    func refusedIndexKeepsTheConnection() throws {
        let server = try #require(ThrottledOriginServer(totalSize: Self.total, refuseAboveConcurrency: 1,
                                                        patternedBody: true, head: Self.matroska))
        defer { server.stop() }
        let (reader, url) = try opened(server, refusedBefore: true)
        defer { reader.markClosed(); reader.close(); OriginRequestBudget.shared.setHostLimit(nil, for: url) }
        #expect(read(reader, at: Self.index) < 0)
        #expect(server.refusedForConcurrency == 1)
        #expect(read(reader, at: 4096) > 0)
        #expect(reader.hasLiveConnectionForTesting)
        #expect(server.requestedRanges.filter { $0.end == nil }.map(\.start) == [0], "\(server.requestedRanges)")
    }

    @Test("an origin that never refused is asked as before, on one connection at a time", .timeLimit(.minutes(1)))
    func unknownOriginIsAskedAsBefore() throws {
        let server = try #require(ThrottledOriginServer(totalSize: Self.total, patternedBody: true, head: Self.matroska))
        defer { server.stop() }
        let (reader, url) = try opened(server, refusedBefore: false)
        defer { reader.markClosed(); reader.close(); OriginRequestBudget.shared.setHostLimit(nil, for: url) }
        #expect(read(reader, at: Self.index) == 4096)
        #expect(server.requestedRanges.contains { $0.start == Self.index && $0.end == nil }, "\(server.requestedRanges)")
    }

    @Test("the first refusal ends the search for a Matroska index, any other film keeps asking",
          .timeLimit(.minutes(1)), arguments: [(true, 509), (true, 403), (true, 458), (true, 460), (false, 509)])
    func firstRefusalEndsTheSearch(_ isMatroska: Bool, status: Int) throws {
        let refusals = 3
        let asked = LockedCounter()
        let made = ThrottledOriginServer(
            totalSize: Self.total, patternedBody: true, head: isMatroska ? Self.matroska : [0, 0, 0, 0],
            respond: { _, offset, _ in
                offset >= Self.index && asked.next() <= refusals ? .status(status) : .serve206
            })
        let server = try #require(made)
        defer { server.stop() }
        let (reader, url) = try opened(server, refusedBefore: false)
        defer { reader.markClosed(); reader.close(); OriginRequestBudget.shared.setHostLimit(nil, for: url) }
        #expect((read(reader, at: Self.index) > 0) == !isMatroska)
        #expect(asked.value == (isMatroska ? 1 : refusals + 1))
    }

    @Test("whatever the refusal is, the index counts as missing for as long as the film is open",
          .timeLimit(.minutes(1)), arguments: [403, 458, 460, 509, 503])
    func everyRefusalCounts(_ status: Int) throws {
        let made = ThrottledOriginServer(totalSize: Self.total, patternedBody: true, head: Self.matroska, respond: { _, offset, _ in
            offset >= Self.index ? .status(status) : .serve206
        })
        let server = try #require(made)
        defer { server.stop() }
        let (reader, url) = try opened(server, refusedBefore: false)
        defer { reader.markClosed(); reader.close(); OriginRequestBudget.shared.setHostLimit(nil, for: url) }
        #expect(!reader.indexIsMissing)
        reader.beginReadDeadline(secondsFromNow: 3)
        #expect(read(reader, at: Self.index) < 0)
        reader.endReadDeadline()
        reader.endIndexPass()
        #expect(reader.indexIsMissing)
        #expect(OriginRequestBudget.shared.hasRefused(url))
    }

    @Test("an index that did not come in time counts as missing, except on a source with spare connections that never refused",
          .timeLimit(.minutes(1)), arguments: [(false, true), (true, true), (false, false), (true, false)])
    func silenceIsNoRefusalWithSpareConnections(_ refusedBefore: Bool, spare: Bool) throws {
        let answersAgain = LockedCounter()
        let made = ThrottledOriginServer(totalSize: Self.total, patternedBody: true, head: Self.matroska, respond: { _, offset, _ in
            offset >= Self.total - 8 * 1024 * 1024 && answersAgain.value == 0 ? .serveThenGoSilent(afterBytes: 0) : .serve206
        })
        let server = try #require(made)
        defer { server.stop() }
        let (reader, url) = try opened(server, refusedBefore: refusedBefore, spare: spare)
        defer { reader.markClosed(); reader.close(); OriginRequestBudget.shared.setHostLimit(nil, for: url) }
        reader.beginReadDeadline(secondsFromNow: 3)
        #expect(read(reader, at: Self.index) < 0)
        reader.endReadDeadline()
        reader.endIndexPass()
        #expect(reader.indexIsMissing == (refusedBefore || !spare))
        #expect(reader.originRefusedRecently(within: 60) == (refusedBefore || !spare))
        _ = answersAgain.next()
        #expect(read(reader, at: 4096) > 0)
        #expect(read(reader, at: Self.index) == 4096)
    }

    @Test("reading past the end of the index is no refusal", .timeLimit(.minutes(1)))
    func endOfTheIndexIsNoRefusal() throws {
        let server = try #require(ThrottledOriginServer(totalSize: Self.total, patternedBody: true, head: Self.matroska))
        defer { server.stop() }
        let (reader, url) = try opened(server, refusedBefore: false)
        defer { reader.markClosed(); reader.close(); OriginRequestBudget.shared.setHostLimit(nil, for: url) }
        #expect(read(reader, at: Self.index) == 4096)
        _ = read(reader, at: Self.total)
        #expect(!reader.indexIsMissing)
        #expect(!OriginRequestBudget.shared.hasRefused(url))
    }

    @Test("the last seconds of a Matroska film keep asking after a refusal", .timeLimit(.minutes(1)))
    func endOfTheFilmKeepsAsking() throws {
        let asked = LockedCounter()
        let made = ThrottledOriginServer(totalSize: Self.total, patternedBody: true, head: Self.matroska, respond: { _, offset, _ in
            offset >= Self.index && asked.next() == 1 ? .status(509) : .serve206
        })
        let server = try #require(made)
        defer { server.stop() }
        let (reader, url) = try opened(server, refusedBefore: true)
        defer { reader.markClosed(); reader.close(); OriginRequestBudget.shared.setHostLimit(nil, for: url) }
        reader.endIndexPass()
        #expect(read(reader, at: Self.index) == 4096)
    }

    @Test("after a refusal a silent answer is given 5 s, not 20", .timeLimit(.minutes(1)))
    func silentAnswerAfterARefusal() throws {
        let far = Self.total / 2
        let asked = LockedCounter()
        let made = ThrottledOriginServer(totalSize: Self.total, patternedBody: true, respond: { _, offset, _ in
            guard offset == far else { return .serve206 }
            switch asked.next() {
            case 1: return .status(509)
            case 2: return .serveThenGoSilent(afterBytes: 0)
            default: return .serve206
            }
        })
        let server = try #require(made)
        defer { server.stop() }
        let (reader, url) = try opened(server, refusedBefore: false)
        defer { reader.markClosed(); reader.close(); OriginRequestBudget.shared.setHostLimit(nil, for: url) }
        let began = Date()
        #expect(read(reader, at: far) > 0)
        let waited = Date().timeIntervalSince(began)
        #expect(waited > 4 && waited < 12, "\(waited)")
    }

    @Test("a slow answer after a refusal is cut off once and then waited for, on a source with spare connections",
          .timeLimit(.minutes(2)))
    func slowAnswerAfterARefusal() throws {
        let far = Self.total / 2
        let asked = LockedCounter()
        let made = ThrottledOriginServer(totalSize: Self.total, patternedBody: true, respond: { _, offset, _ in
            guard offset == far else { return .serve206 }
            guard asked.next() > 1 else { return .status(509) }
            Thread.sleep(forTimeInterval: 8)
            return .serve206
        })
        let server = try #require(made)
        defer { server.stop() }
        let (reader, url) = try opened(server, refusedBefore: false, spare: true)
        defer { reader.markClosed(); reader.close(); OriginRequestBudget.shared.setHostLimit(nil, for: url) }
        let began = Date()
        #expect(read(reader, at: far) > 0)
        let waited = Date().timeIntervalSince(began)
        #expect(asked.value == 3)
        #expect(waited > 12 && waited < 20, "\(waited)")
    }

    @Test("without spare connections every silent answer after a refusal is asked for again after 5 s",
          .timeLimit(.minutes(1)))
    func silentAnswersWithoutSpareConnections() throws {
        let far = Self.total / 2
        let asked = LockedCounter()
        let made = ThrottledOriginServer(totalSize: Self.total, patternedBody: true, respond: { _, offset, _ in
            guard offset == far else { return .serve206 }
            switch asked.next() {
            case 1: return .status(509)
            case 2, 3: return .serveThenGoSilent(afterBytes: 0)
            default: return .serve206
            }
        })
        let server = try #require(made)
        defer { server.stop() }
        let (reader, url) = try opened(server, refusedBefore: false)
        defer { reader.markClosed(); reader.close(); OriginRequestBudget.shared.setHostLimit(nil, for: url) }
        let began = Date()
        #expect(read(reader, at: far) > 0)
        let waited = Date().timeIntervalSince(began)
        #expect(asked.value == 4)
        #expect(waited > 9 && waited < 18, "\(waited)")
    }

    @Test("a source that redirects keeps the word of the host for the address it loaded")
    func spareConnectionsAcrossARedirect() throws {
        let budget = OriginRequestBudget()
        let portal = try #require(URL(string: "http://portal.example:8080/movie.mkv"))
        let edge = try #require(URL(string: "http://edge.example:9090/movie.mkv"))
        budget.setHostLimit(1, for: portal)
        budget.noteRedirect(from: portal, to: edge)
        #expect(!budget.hasSpareConnections(portal) && !budget.hasSpareConnections(edge))
        budget.setHostLimit(1, hasSpareConnections: true, for: portal)
        #expect(budget.hasSpareConnections(portal) && budget.hasSpareConnections(edge))
        budget.setHostLimit(1, for: portal)
        #expect(!budget.hasSpareConnections(portal))
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func next() -> Int { lock.withLock { count += 1; return count } }
}
