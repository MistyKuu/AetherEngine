import Testing
import Foundation
@testable import AetherEngine

/// A live HLS source refused for a while, as a connection-limited IPTV panel refuses an account's
/// sessions with 509 while another device holds its last slot, keeps its session: the ingest asks
/// again every second and carries on the moment it is served, and the refusals arm no pacer, which
/// would hold the requests after them. A session URL the panel keeps refusing, or revoked, is asked
/// for afresh through the URL the host loaded.
@Suite("Live HLS ingest rides out refusals", .offCooperativePool, .timeLimit(.minutes(3)))
struct HLSLiveIngestRefusalTests {

    // MARK: - Loopback origin

    /// One HTTP/1.1 response per connection (Connection: close), scripted per request.
    private final class ScriptedOrigin: @unchecked Sendable {
        struct Response {
            var status: Int
            var headers: [String: String] = [:]
            var body = Data()
        }

        let port: UInt16
        private let listener: LoopbackListener
        private let respond: @Sendable (_ path: String, _ index: Int) -> Response
        private let lock = NSLock()
        private var counts: [String: Int] = [:]

        /// `respond` gets each request's path and how many requests for that path came before it.
        init?(respond: @escaping @Sendable (_ path: String, _ index: Int) -> Response) {
            self.respond = respond
            guard let listener = LoopbackListener(backlog: 16) else { return nil }
            self.listener = listener
            port = listener.port
            listener.start { [weak self] conn in
                guard let self else { close(conn); return false }
                Thread.detachNewThread { [weak self] in
                    self?.serve(conn)
                }
                return true
            }
        }

        func stop() {
            listener.stop()
        }

        func requestCount(_ path: String) -> Int {
            lock.withLock { counts[path] ?? 0 }
        }

        func url(_ path: String) -> URL {
            URL(string: "http://127.0.0.1:\(port)\(path)")!
        }

        private func serve(_ conn: Int32) {
            defer { close(conn) }
            var request = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while request.range(of: Data("\r\n\r\n".utf8)) == nil {
                let n = read(conn, &buf, buf.count)
                guard n > 0 else { return }
                request.append(contentsOf: buf[0..<n])
                if request.count > 64 * 1024 { return }
            }
            guard let head = String(data: request, encoding: .utf8),
                  let requestLine = head.components(separatedBy: "\r\n").first else { return }
            let parts = requestLine.components(separatedBy: " ")
            guard parts.count >= 2 else { return }
            let path = parts[1]

            let index: Int = lock.withLock {
                let index = counts[path] ?? 0
                counts[path] = index + 1
                return index
            }
            let response = respond(path, index)
            var header = "HTTP/1.1 \(response.status) \(response.status == 200 ? "OK" : "Status")\r\n"
            for (field, value) in response.headers {
                header += "\(field): \(value)\r\n"
            }
            header += "Content-Length: \(response.body.count)\r\nConnection: close\r\n\r\n"
            _ = header.withCString { write(conn, $0, strlen($0)) }
            response.body.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = write(conn, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                    guard n > 0 else { return }
                    offset += n
                }
            }
        }
    }

    // MARK: - Media

    /// Valid sync bytes at 188-byte cadence, the payload stamped with the segment's index, so the
    /// order the bytes leave the FIFO in is checkable.
    private static func segment(_ index: Int) -> Data {
        var data = Data(capacity: 4 * 188)
        for packet in 0..<4 {
            var ts = [UInt8](repeating: UInt8(truncatingIfNeeded: index), count: 188)
            ts[0] = 0x47
            ts[1] = UInt8(truncatingIfNeeded: packet)
            data.append(contentsOf: ts)
        }
        return data
    }

    /// 1 s segments `0..<count`, segment URIs relative to the playlist.
    private static func playlist(count: Int, endList: Bool) -> Data {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:1", "#EXT-X-MEDIA-SEQUENCE:0"]
        for index in 0..<count {
            lines.append("#EXTINF:1.0,")
            lines.append("seg\(index).ts")
        }
        if endList { lines.append("#EXT-X-ENDLIST") }
        return Data(lines.joined(separator: "\n").utf8)
    }

    private static func segmentIndex(_ path: String) -> Int? {
        guard let name = path.components(separatedBy: "/").last,
              name.hasPrefix("seg"), name.hasSuffix(".ts") else { return nil }
        return Int(name.dropFirst(3).dropLast(3))
    }

    /// Everything the reader hands out until EOF or `expectedBytes`. No deadline of its own; the
    /// suite's `.timeLimit` catches a hang (see `TestWaiting`).
    private func drain(_ reader: HLSLiveIngestReader, expectedBytes: Int) async throws -> Data {
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var data = Data()
            var done = false
        }
        let box = Box()
        Thread.detachNewThread {
            var buf = [UInt8](repeating: 0, count: 32 * 1024)
            while true {
                let n = buf.withUnsafeMutableBufferPointer {
                    reader.read($0.baseAddress, size: Int32($0.count))
                }
                if n <= 0 { break }
                box.lock.lock()
                box.data.append(contentsOf: buf[0..<Int(n)])
                let enough = box.data.count >= expectedBytes
                box.lock.unlock()
                if enough { break }
            }
            box.lock.withLock { box.done = true }
        }
        try await waitFor { box.lock.withLock { box.done } }
        return box.lock.withLock { box.data }
    }

    // MARK: - Tests

    @Test("a refused refresh is asked again until it is served, and arms no pacer")
    func refusedRefreshRetriesSteadily() async throws {
        // The join reads seg0..7 and takes seg1..7; the next four refreshes are refused with 509, as
        // a panel refuses while another device holds the account's last slot; the fifth lists
        // seg0..15 with ENDLIST. The 7.36.0 ladder waited 1, 2 and 4 s between them, and its 12 s
        // budget had no room for the fifth.
        let refusals = 4
        let origin = try #require(ScriptedOrigin { path, index in
            if path == "/media.m3u8" {
                switch index {
                case 0: return .init(status: 200, body: Self.playlist(count: 8, endList: false))
                case 1...refusals: return .init(status: 509)
                default: return .init(status: 200, body: Self.playlist(count: 16, endList: true))
                }
            }
            if let segment = Self.segmentIndex(path) { return .init(status: 200, body: Self.segment(segment)) }
            return .init(status: 404)
        })
        defer { origin.stop() }

        let url = origin.url("/media.m3u8")
        let reader = HLSLiveIngestReader(playlistURL: url)
        defer { reader.close() }
        #expect(reader.resolveSegmentFormatHint() == "mpegts")

        let expected = (1..<16).map(Self.segment).reduce(Data(), +)
        let got = try await drain(reader, expectedBytes: expected.count)

        #expect(reader.terminalError == nil)
        #expect(got == expected)
        #expect(origin.requestCount("/media.m3u8") == refusals + 2)
        #expect(reader.refreshRetryBudgetInForce == HLSLiveIngestReader.refreshRetryBudget)
        // The refusals were not charged to the origin, so nothing after them waits on a pacer.
        #expect(!OriginRequestBudget.shared.isPaced(url))
    }

    @Test("a refused segment is fetched again at the same pace")
    func refusedSegmentRetriesSteadily() async throws {
        // seg9 is refused four times before it is served. The 7.36.0 fetch made three attempts and
        // went terminal.
        let refusals = 4
        let origin = try #require(ScriptedOrigin { path, index in
            if path == "/media.m3u8" {
                return .init(status: 200, body: Self.playlist(count: index == 0 ? 8 : 16, endList: index > 0))
            }
            if let segment = Self.segmentIndex(path) {
                if segment == 9, index < refusals { return .init(status: 509) }
                return .init(status: 200, body: Self.segment(segment))
            }
            return .init(status: 404)
        })
        defer { origin.stop() }

        let url = origin.url("/media.m3u8")
        let reader = HLSLiveIngestReader(playlistURL: url)
        defer { reader.close() }

        let expected = (1..<16).map(Self.segment).reduce(Data(), +)
        let got = try await drain(reader, expectedBytes: expected.count)

        #expect(reader.terminalError == nil)
        #expect(got == expected)
        #expect(origin.requestCount("/seg9.ts") == refusals + 1)
        #expect(!OriginRequestBudget.shared.isPaced(url))
    }

    @Test("a session URL that stays refused is asked for again through the loaded URL")
    func refusedSessionURLIsResolvedAfresh() async throws {
        // The loaded URL redirects to a session URL, as an IPTV panel's does. Once another device
        // has taken the account's last slot, the panel goes on refusing the session it evicted with
        // 509, while a fresh session from the loaded URL is admitted at once.
        let origin = try #require(ScriptedOrigin { path, index in
            switch path {
            case "/live/1.m3u8":
                return .init(status: 302, headers: ["Location": "/hls/session\(index + 1)/media.m3u8"])
            case "/hls/session1/media.m3u8":
                return index == 0
                    ? .init(status: 200, body: Self.playlist(count: 8, endList: false))
                    : .init(status: 509)
            case "/hls/session2/media.m3u8":
                return .init(status: 200, body: Self.playlist(count: 16, endList: true))
            default:
                if let segment = Self.segmentIndex(path) { return .init(status: 200, body: Self.segment(segment)) }
                return .init(status: 404)
            }
        })
        defer { origin.stop() }

        let url = origin.url("/live/1.m3u8")
        let reader = HLSLiveIngestReader(playlistURL: url)
        defer { reader.close() }

        let expected = (1..<16).map(Self.segment).reduce(Data(), +)
        let got = try await drain(reader, expectedBytes: expected.count)

        #expect(reader.terminalError == nil)
        #expect(got == expected)
        #expect(origin.requestCount("/hls/session1/media.m3u8")
                == 1 + HLSLiveIngestReader.sessionURLRefusalsBeforeReresolve)
        #expect(origin.requestCount("/live/1.m3u8") == 2)
        #expect(origin.requestCount("/hls/session2/seg15.ts") == 1)
        #expect(!OriginRequestBudget.shared.isPaced(url))
    }

    @Test("a revoked session URL is asked for again through the loaded URL")
    func revokedSessionURLIsResolvedAfresh() async throws {
        // The loaded URL redirects to a session URL, as an IPTV panel's does. The first session's
        // playlist then answers 403, revoked; the loaded URL hands out a second session, whose
        // playlist lists on with ENDLIST, and whose segments resolve against it.
        let origin = try #require(ScriptedOrigin { path, index in
            switch path {
            case "/live/1.m3u8":
                return .init(status: 302, headers: ["Location": "/hls/session\(index + 1)/media.m3u8"])
            case "/hls/session1/media.m3u8":
                return index == 0
                    ? .init(status: 200, body: Self.playlist(count: 8, endList: false))
                    : .init(status: 403)
            case "/hls/session2/media.m3u8":
                return .init(status: 200, body: Self.playlist(count: 16, endList: true))
            default:
                if let segment = Self.segmentIndex(path) { return .init(status: 200, body: Self.segment(segment)) }
                return .init(status: 404)
            }
        })
        defer { origin.stop() }

        let reader = HLSLiveIngestReader(playlistURL: origin.url("/live/1.m3u8"))
        defer { reader.close() }

        let expected = (1..<16).map(Self.segment).reduce(Data(), +)
        let got = try await drain(reader, expectedBytes: expected.count)

        #expect(reader.terminalError == nil)
        #expect(got == expected)
        #expect(origin.requestCount("/live/1.m3u8") == 2)
        #expect(origin.requestCount("/hls/session1/media.m3u8") == 2)
        #expect(origin.requestCount("/hls/session2/media.m3u8") == 1)
        // The second session's segments were fetched from it.
        #expect(origin.requestCount("/hls/session2/seg15.ts") == 1)
    }

    @Test("a source without a separate session URL still ends on a gone playlist")
    func goneDirectPlaylistIsTerminal() async throws {
        let origin = try #require(ScriptedOrigin { path, index in
            if path == "/media.m3u8" {
                return index == 0
                    ? .init(status: 200, body: Self.playlist(count: 8, endList: false))
                    : .init(status: 404)
            }
            if let segment = Self.segmentIndex(path) { return .init(status: 200, body: Self.segment(segment)) }
            return .init(status: 404)
        })
        defer { origin.stop() }

        let reader = HLSLiveIngestReader(playlistURL: origin.url("/media.m3u8"))
        defer { reader.close() }

        let joined = (1..<8).map(Self.segment).reduce(Data(), +)
        _ = try await drain(reader, expectedBytes: joined.count + 1)
        #expect(reader.terminalError == .playlistUnreachable(status: 404))
        #expect(origin.requestCount("/media.m3u8") == 2)
    }

    @Test("a broken refresh that is not a refusal ends on the short budget")
    func brokenRefreshEndsOnShortBudget() async throws {
        // 502 is a broken gateway, not an origin saying "not now": a dead channel must reach the
        // host's reopen or fallback after the short budget, not after the minute a refusal gets.
        let origin = try #require(ScriptedOrigin { path, index in
            if path == "/media.m3u8" {
                return index == 0
                    ? .init(status: 200, body: Self.playlist(count: 8, endList: false))
                    : .init(status: 502)
            }
            if let segment = Self.segmentIndex(path) { return .init(status: 200, body: Self.segment(segment)) }
            return .init(status: 404)
        })
        defer { origin.stop() }

        let reader = HLSLiveIngestReader(playlistURL: origin.url("/media.m3u8"))
        defer { reader.close() }

        let joined = (1..<8).map(Self.segment).reduce(Data(), +)
        _ = try await drain(reader, expectedBytes: joined.count + 1)
        #expect(reader.terminalError == .playlistUnreachable(status: 502))
        // The budget the reader gave up under, not the elapsed time: a starved runner stretches the
        // wall clock past any bound even when the reader chose right (AetherEngine#1291).
        #expect(reader.refreshRetryBudgetInForce == HLSLiveIngestReader.unreachableRetryBudget)
        // Refreshes are paced at a fixed interval and the deadline is wall time, so a starved runner
        // can only lower this count; the minute a refusal gets would roughly quintuple it.
        let failedRefreshes = origin.requestCount("/media.m3u8") - 1
        let shortBudgetAttempts = Int(HLSLiveIngestReader.unreachableRetryBudget
            / HLSLiveIngestReader.refusedRefreshRetryInterval) + 1
        #expect(failedRefreshes <= shortBudgetAttempts)
    }

    @Test("only a refusal gets the long retry budget")
    func retryBudgets() {
        for status in [429, 503, 509] {
            #expect(HLSLiveIngestReader.retryBudget(forStatus: status) == HLSLiveIngestReader.refreshRetryBudget)
        }
        for status: Int? in [500, 502, 504, nil] {
            #expect(HLSLiveIngestReader.retryBudget(forStatus: status) == HLSLiveIngestReader.unreachableRetryBudget)
        }
        #expect(HLSLiveIngestReader.unreachableRetryBudget < HLSLiveIngestReader.refreshRetryBudget)
    }

    @Test("a link-outage error after the first delivered segment gets the network-loss budget, and only then")
    func issue1241MidStreamNetworkLossBudget() {
        // A link outage mid-stream is usually the viewer's network (a satellite handover goes
        // silent for 10 to 15 s); at tune it is a dead channel that should fail over fast.
        for code: URLError.Code in [.timedOut, .networkConnectionLost, .notConnectedToInternet,
                                    .cannotFindHost, .dnsLookupFailed] {
            let err = URLError(code)
            #expect(HLSLiveIngestReader.retryBudget(forStatus: nil, error: err, afterDelivery: true)
                    == HLSLiveIngestReader.midStreamNetworkLossRetryBudget)
            #expect(HLSLiveIngestReader.retryBudget(forStatus: nil, error: err, afterDelivery: false)
                    == HLSLiveIngestReader.unreachableRetryBudget)
        }
        // Origin-side transport errors (refused connection, TLS failure) stay on the 12 s failover budget.
        for code: URLError.Code in [.cannotConnectToHost, .serverCertificateUntrusted, .secureConnectionFailed] {
            #expect(HLSLiveIngestReader.retryBudget(forStatus: nil, error: URLError(code), afterDelivery: true)
                    == HLSLiveIngestReader.unreachableRetryBudget)
        }
        // An HTTP answer is not a lost network: a 5xx keeps the short budget, a refusal the long one.
        for status in [500, 502, 504] {
            #expect(HLSLiveIngestReader.retryBudget(forStatus: status, afterDelivery: true)
                    == HLSLiveIngestReader.unreachableRetryBudget)
        }
        #expect(HLSLiveIngestReader.retryBudget(forStatus: 509, afterDelivery: true)
                == HLSLiveIngestReader.refreshRetryBudget)
        #expect(HLSLiveIngestReader.midStreamNetworkLossRetryBudget > 15,
                "must outlast a 10 to 15 s handover")
        #expect(HLSLiveIngestReader.midStreamNetworkLossRetryBudget < HLSLiveIngestReader.refreshRetryBudget)
    }

    @Test("the wait between retries is a second, or what the origin asks for up to five")
    func retryWaits() {
        #expect(HLSLiveIngestReader.retryWait(retryAfter: nil) == 1)
        #expect(HLSLiveIngestReader.retryWait(retryAfter: 0) == 1)
        #expect(HLSLiveIngestReader.retryWait(retryAfter: 3) == 3)
        #expect(HLSLiveIngestReader.retryWait(retryAfter: 120) == 5)
        #expect(HLSLiveIngestReader.isGoneStatus(403))
        #expect(HLSLiveIngestReader.isGoneStatus(404))
        #expect(!HLSLiveIngestReader.isGoneStatus(429))
        #expect(!HLSLiveIngestReader.isGoneStatus(408))
        #expect(!HLSLiveIngestReader.isGoneStatus(509))
        #expect(!HLSLiveIngestReader.isGoneStatus(503))
    }

    @Test("a refused session URL gives way to the loaded URL after two refusals, and only a session URL does")
    func refreshURLChoice() {
        let session = URL(string: "http://127.0.0.1:1/hls/s1/media.m3u8")!
        let loaded = URL(string: "http://127.0.0.1:1/live/1.m3u8")!
        func next(_ failures: Int, from current: URL, canReresolve: Bool = true) -> URL {
            HLSLiveIngestReader.nextRefreshURL(after: failures, current: current, sessionURL: session,
                                               loadedURL: loaded, canReresolve: canReresolve)
        }
        #expect(next(1, from: session) == session)
        #expect(next(2, from: session) == loaded)
        #expect(next(5, from: loaded) == loaded)
        #expect(next(9, from: session, canReresolve: false) == session)
    }

    // MARK: - Qualities

    /// A live master with two qualities of 1 s segments that list one more every second. The better one stamps
    /// its segments with their number, the other one with 100 more. Requests for the slow ones share one line.
    private func qualities(slowFrom: Int, lowerExists: Bool = true) throws -> ScriptedOrigin {
        let started = Date()
        let line = NSLock()
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1280x720,CODECS="avc1.42c020,mp4a.40.2"
        hi/media.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,CODECS="avc1.42c01f,mp4a.40.2"
        lo/media.m3u8
        """
        return try #require(ScriptedOrigin { path, _ in
            let lower = path.hasPrefix("/lo/")
            if path == "/master.m3u8" { return .init(status: 200, body: Data(master.utf8)) }
            if lower, !lowerExists { return .init(status: 404) }
            if path.hasSuffix("/media.m3u8") {
                let count = 4 + Int(Date().timeIntervalSince(started))
                return .init(status: 200, body: Self.playlist(count: count, endList: false))
            }
            guard let index = Self.segmentIndex(path) else { return .init(status: 404) }
            if !lower, index >= slowFrom { line.withLock { Thread.sleep(forTimeInterval: 4) } }
            return .init(status: 200, body: Self.segment(lower ? 100 + index : index))
        })
    }

    private func stamps(_ data: Data) -> [Int] {
        stride(from: 2, to: data.count, by: 4 * 188).map { Int(data[$0]) }
    }

    @Test("a better quality that stops keeping up is left at the segment that did not come, with none lost")
    func goesDown() async throws {
        let origin = try qualities(slowFrom: 5)
        defer { origin.stop() }
        let reader = HLSLiveIngestReader(playlistURL: origin.url("/master.m3u8"))
        defer { reader.close() }
        let got = stamps(try await drain(reader, expectedBytes: 9 * 4 * 188))
        #expect(reader.terminalError == nil)
        let first = try #require(got.first)
        #expect(got == (first..<5).map { $0 } + (105..<(105 + got.count - (5 - first))).map { $0 })
        #expect(LiveQualityMemory.shared.bandwidth(for: origin.url("/master.m3u8")) == 800_000)
    }

    @Test("a better quality too slow from the first segment is left after the join, with none lost or twice")
    func goesDownFromTheStart() async throws {
        let origin = try qualities(slowFrom: 0)
        defer { origin.stop() }
        let reader = HLSLiveIngestReader(playlistURL: origin.url("/master.m3u8"))
        defer { reader.close() }
        let got = stamps(try await drain(reader, expectedBytes: 9 * 4 * 188))
        #expect(reader.terminalError == nil)
        let numbers = got.map { $0 % 100 }
        let first = try #require(numbers.first)
        #expect(numbers == (first..<(first + got.count)).map { $0 })
        #expect(got.last ?? 0 >= 100)
    }

    @Test("the next reader of the master starts at the quality the last one went down to")
    func startsWhereItEnded() async throws {
        let origin = try qualities(slowFrom: 0)
        defer { origin.stop() }
        LiveQualityMemory.shared.remember(800_000, for: origin.url("/master.m3u8"))
        let reader = HLSLiveIngestReader(playlistURL: origin.url("/master.m3u8"))
        defer { reader.close() }
        let got = stamps(try await drain(reader, expectedBytes: 2 * 4 * 188))
        #expect(got.allSatisfy { $0 >= 100 })
        #expect(origin.requestCount("/hi/media.m3u8") == 0)
    }

    @Test("without the other quality at the address the master names, the stream stays where it is")
    func staysWhenTheOtherIsGone() async throws {
        let origin = try qualities(slowFrom: 5, lowerExists: false)
        defer { origin.stop() }
        let reader = HLSLiveIngestReader(playlistURL: origin.url("/master.m3u8"))
        defer { reader.close() }
        let got = stamps(try await drain(reader, expectedBytes: 6 * 4 * 188))
        #expect(reader.terminalError == nil)
        let first = try #require(got.first)
        #expect(got == (first..<(first + got.count)).map { $0 })
    }

    /// The same master in fMP4, each quality with an init section of its own.
    private func fragmentedQualities(slowFrom: Int, otherInit: Data) throws -> ScriptedOrigin {
        let started = Date()
        let line = NSLock()
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=16x16,CODECS="avc1.42c020"
        hi/media.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=32x48,CODECS="avc1.42c01f"
        lo/media.m3u8
        """
        return try #require(ScriptedOrigin { path, _ in
            let lower = path.hasPrefix("/lo/")
            if path == "/master.m3u8" { return .init(status: 200, body: Data(master.utf8)) }
            if path.hasSuffix("/init.mp4") {
                return .init(status: 200, body: lower ? otherInit : FragmentedMP4LiveFixture.initSection(.video))
            }
            if path.hasSuffix("/media.m3u8") {
                let count = 4 + Int(Date().timeIntervalSince(started))
                let text = String(decoding: Self.playlist(count: count, endList: false), as: UTF8.self)
                    .replacingOccurrences(of: "#EXT-X-MEDIA-SEQUENCE:0", with: "#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-MAP:URI=\"init.mp4\"")
                return .init(status: 200, body: Data(text.utf8))
            }
            guard let index = Self.segmentIndex(path) else { return .init(status: 404) }
            if !lower, index >= slowFrom { line.withLock { Thread.sleep(forTimeInterval: 4) } }
            return .init(status: 200, body: Self.fragment(index, lower: lower))
        })
    }

    private static func fragment(_ index: Int, lower: Bool) -> Data {
        FragmentedMP4LiveFixture.fragment(.video, index: 1 + (index + (lower ? 2 : 0)) % 5,
                                          decodeTime: Int64(index) * FragmentedMP4LiveFixture.videoFragmentTicks)
    }

    @Test("in fMP4 the other quality goes on in the same stream, and the new picture is told from its first keyframe")
    func goesDownInsideAnFMP4Stream() async throws {
        let origin = try fragmentedQualities(slowFrom: 5, otherInit: FragmentedInitProfileTests.otherPicture())
        defer { origin.stop() }
        let reader = HLSLiveIngestReader(playlistURL: origin.url("/master.m3u8"))
        reader.followPictures()
        defer { reader.close() }
        let opening = FragmentedMP4LiveFixture.initSection(.video)
        let bytes = (1..<10).reduce(opening.count) { $0 + Self.fragment($1, lower: false).count }
        let got = try await drain(reader, expectedBytes: bytes)
        #expect(!reader.endedAtCarriageSeam)
        let change = try #require((5..<10).first { change in
            (1..<4).contains { first in
                let expected = (first..<14).reduce(opening) { $0 + Self.fragment($1, lower: $1 >= change) }
                return expected.starts(with: got)
            }
        }, "every segment once, in order, the lower quality from one of them on, no second init")
        let profile = try #require(FragmentedInitProfile(opening))
        func picture(at index: Int) throws -> LivePictureConfig? {
            reader.picture(atKeyframe: try #require(profile.pictureStart(ofSegment: Self.fragment(index, lower: false))),
                           timescale: Int(FragmentedMP4LiveFixture.videoTimescale))
        }
        #expect(try picture(at: change - 1) == nil)
        #expect(try picture(at: change)?.width == 32)
        #expect(try picture(at: change + 1)?.width == 32)
    }

    @Test("an fMP4 quality on another clock still ends the stream")
    func otherClockEndsTheStream() async throws {
        let other = try FragmentedInitProfileTests.patched(FragmentedInitProfileTests.otherPicture(), after: "mdhd",
                                                           offset: 12, with: [0, 0, 0x3E, 0x80])
        let origin = try fragmentedQualities(slowFrom: 5, otherInit: other)
        defer { origin.stop() }
        let reader = HLSLiveIngestReader(playlistURL: origin.url("/master.m3u8"))
        reader.followPictures()
        defer { reader.close() }
        _ = try await drain(reader, expectedBytes: .max)
        #expect(reader.endedAtCarriageSeam)
        #expect(reader.terminalError == nil)
    }

    @Test("while a recording runs, a quality that needs a stream of its own is not taken and no segment is lost")
    func recordingStaysWithItsStream() async throws {
        let other = try FragmentedInitProfileTests.patched(FragmentedInitProfileTests.otherPicture(), after: "mdhd",
                                                           offset: 12, with: [0, 0, 0x3E, 0x80])
        let origin = try fragmentedQualities(slowFrom: 5, otherInit: other)
        defer { origin.stop() }
        let reader = HLSLiveIngestReader(playlistURL: origin.url("/master.m3u8"))
        reader.followPictures()
        reader.noteRecording(true)
        defer { reader.close() }
        let opening = FragmentedMP4LiveFixture.initSection(.video)
        let bytes = (1..<10).reduce(opening.count) { $0 + Self.fragment($1, lower: false).count }
        let got = try await drain(reader, expectedBytes: bytes)
        #expect(!reader.endedAtCarriageSeam)
        #expect((1..<4).contains { first in
            (first..<14).reduce(opening) { $0 + Self.fragment($1, lower: false) }.starts(with: got)
        })
    }
}
