import Foundation
import Testing
@testable import Smotri

@MainActor
struct UnifiedPlaybackModelTests {
    @Test func groupsStudioAcrossProvidersWithoutLosingQualityOrFallback() throws {
        let url = try #require(URL(string: "https://example.test/video.m3u8"))
        let options = [
            PlaybackOption(id: "yummy:1", source: "YummyAnime", label: "AniLibria · CVH", location: .direct(url)),
            PlaybackOption(id: "animego:1", source: "AnimeGo", label: "AniLiberty", location: .direct(url)),
            PlaybackOption(id: "aniliberty:1:480p", source: "AniLiberty", label: "480p", location: .direct(url)),
            PlaybackOption(id: "aniliberty:1:1080p", source: "AniLiberty", label: "1080p", location: .direct(url)),
            PlaybackOption(id: "yummy:2", source: "YummyAnime", label: "Другой голос · CVH", location: .direct(url))
        ]
        let groups = playbackVoiceGroups(options)
        #expect(groups.count == 2)
        #expect(groups.first?.id == "aniliberty")
        #expect(groups.first?.variants.map(\.id) == ["aniliberty:1:1080p", "aniliberty:1:480p", "animego:1", "yummy:1"])
        #expect(groups.last?.variants.count == 1)
    }

    @Test func preservesHistoryVoiceFormat() throws {
        let url = try #require(URL(string: "https://example.test/video.m3u8"))
        let option = PlaybackOption(id: "yummy:42", source: "YummyAnime", label: "Studio · CVH", location: .direct(url))
        #expect(option.historyVoice == "YummyAnime · Studio · CVH")
        #expect(option.studio == "Studio")
        #expect(option.quality == nil)
    }

    @Test func rejectsInvalidNativeStreamURL() throws {
        let json = #"{"id":"e","ordinal":1,"hls_480":"http://example.test/video.m3u8","hls_720":"https://example.test/video.m3u8"}"#
        let episode = try JSONDecoder().decode(Episode.self, from: Data(json.utf8))
        #expect(episode.catalogEpisode.options.map(\.label) == ["720p"])
    }
}
