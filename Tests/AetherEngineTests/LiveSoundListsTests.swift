import Foundation
import Testing
@testable import AetherEngine

/// A live master whose sound languages are playlists of their own: which one is read, and what the host lists.
@Suite("Live sound lists")
struct LiveSoundListsTests {

    private let master = """
    #EXTM3U
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="snd",NAME="English",LANGUAGE="en",DEFAULT=YES,URI="v1/index.m3u8"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="snd",NAME="Polski",LANGUAGE="pl",DEFAULT=NO,URI="v2/index.m3u8"
    #EXT-X-STREAM-INF:BANDWIDTH=800000,AUDIO="snd"
    v0/index.m3u8
    """

    private func entries() throws -> [LiveSoundLists.Entry] {
        guard case .master(let parsed) = try HLSPlaylistParser.parse(master) else {
            Issue.record("not read as a master")
            return []
        }
        return parsed.audioRenditions.map { .init(name: $0.name, language: $0.language, isDefault: $0.isDefault) }
    }

    @Test("name and language are read from the master")
    func readsNames() throws {
        #expect(try entries() == [.init(name: "English", language: "en", isDefault: true),
                                  .init(name: "Polski", language: "pl", isDefault: false)])
    }

    @Test("the asked id wins, then a preferred language, then the provider's default")
    func chooses() throws {
        let lists = try entries()
        #expect(LiveSoundLists.choose(among: lists, id: nil, languages: []) == 0)
        #expect(LiveSoundLists.choose(among: lists, id: nil, languages: ["de", "pol"]) == 1)
        #expect(LiveSoundLists.choose(among: lists, id: 65_536, languages: ["pl"]) == 0)
        #expect(LiveSoundLists.choose(among: lists, id: 65_537, languages: ["en"]) == 1)
        #expect(LiveSoundLists.choose(among: lists, id: 65_538, languages: []) == 0, "an id the master lacks")
        #expect(LiveSoundLists.choose(among: lists, id: 65_535, languages: ["pl"]) == 1, "a stream index is no list")
        #expect(LiveSoundLists.choose(among: [], id: nil, languages: []) == nil)
    }

    @Test("without a default the first list is read")
    func noDefault() {
        let lists = [LiveSoundLists.Entry(name: "A", language: nil, isDefault: false),
                     LiveSoundLists.Entry(name: "B", language: nil, isDefault: false)]
        #expect(LiveSoundLists.choose(among: lists, id: nil, languages: ["en"]) == 0)
    }

    @Test("the host gets one track for each list, with the id it passes back")
    func lists() throws {
        let read = TrackInfo(id: 0, name: "", codec: "aac", language: nil, channels: 2, isDefault: false)
        let tracks = LiveSoundLists(entries: try entries(), chosen: 1).tracks(like: read)
        #expect(tracks.map(\.id) == [65_536, 65_537])
        #expect(tracks.map(\.language) == ["en", "pl"])
        #expect(tracks.map(\.channels) == [2, 2])
        #expect(LiveSoundLists.index(ofID: tracks[1].id) == 1)
    }
}
