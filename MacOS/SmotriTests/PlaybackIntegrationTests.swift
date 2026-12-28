import CoreAudio
import Foundation
import Testing
@testable import Smotri

@MainActor
struct PlaybackIntegrationTests {
    @Test func genreRankingKeepsMostRecentTie() {
        let genres = Recommendations.mostFrequentGenres(in: [
            ["Фантастика", "Драма", "Спорт"], ["Драма", "Комедия"], ["Комедия", "Фантастика"]
        ])
        #expect(genres == ["Фантастика", "Драма", "Комедия"])
        #expect(Recommendations.mostFrequentGenres(in: [], limit: 0).isEmpty)
    }

    @Test func noRecoveryDuringPauseOrNormalBufferProgress() {
        var monitor = StallMonitor()
        func recover(position: Double, now: Double, active: Bool) -> Bool {
            monitor.recover(position: position, now: now, active: active)
        }
        for tick in 0...40 {
            #expect(!recover(position: Double(tick) / 4, now: Double(tick), active: true))
        }
        #expect(!recover(position: 10, now: 100, active: false))
        #expect(!recover(position: 10, now: 101, active: true))
        #expect(recover(position: 10, now: 107, active: true))
        #expect(!recover(position: 10, now: 113, active: true))
        #expect(recover(position: 10, now: 119, active: true))
        #expect(recover(position: 10, now: 143, active: true))
        #expect(!recover(position: 10, now: 250, active: true))
        #expect(!recover(position: 12, now: 251, active: true))
        #expect(recover(position: 12, now: 257, active: true))
    }

    @Test func playerOwnsDestination() throws {
        func option(_ id: String, _ provider: PlaybackProviderID) -> PlaybackOption {
            PlaybackOption(id: id, source: "Озвучка", label: "Тест",
                           location: .direct(URL(string: "https://example.org/a.m3u8")!), provider: provider)
        }
        let uuid = UUID().uuidString
        #expect(HistoryDestination(option("aniliberty:\(uuid):720p", .aniLiberty)) == .liberty(uuid))
        #expect(HistoryDestination(option("yummy:18", .yummy)) == .yummy(18))
        #expect(HistoryDestination(option("yummy:18", .animeGo)) == nil)
        #expect(HistoryDestination(option("cvh:1:9000", .yummy)) == nil)
        var voice = try #require(AnimeGoAPI.parseVoices("""
            <button data-provider-title="AniBoom" data-translation-title="Studio" data-translation-id="23"
                    data-player="https://aniboom.one/video"></button>
            """).first)
        voice.remoteEpisode = 344
        let go = try #require(CatalogPlaybackAPI.unifiedOptions(for: [voice], animeID: "27", episode: 3, pageURL: nil).first)
        #expect(HistoryDestination(go) == .animeGo(anime: 27, episode: 344, translation: 23))
    }

    @Test func importAnimeGoWithoutOverwritingLocalOrRestoringHidden() throws {
        let fragment = """
        <div data-continue-watching-target="slide">
        <a href="/anime/example-777#player"><img src="https://img.animego.me/v/250x350/anime/65/example">
        <span class="cw__episode text-nowrap">Серия 3</span>
        <span class="cw__time text-truncate"> 1:02:01 / 1:30:00 </span>
        <div class="cw__title">Тест &amp; пример</div></a></div>
        """
        let row = try #require(AnimeGoAccount.parseContinueWatching(fragment).first)
        #expect(row.poster == "https://img.animego.me/v/250x350/anime/65/example")
        #expect(row.position == 3721)
        #expect(row.releaseID == -777)
        #expect(row.episodeID == "3")
        #expect(row.title == "Тест & пример")
        let history = WatchHistory(defaults: nil)
        var local = row
        local.updatedAt = .now
        local.position = 302
        local.poster = nil
        history.save(local)
        let group = try #require(history.visibleTitles.first)
        history.hide(group)
        history.mergeRemote([row])
        #expect(history.visibleTitles.isEmpty)
        history.restore(group)
        #expect(history.visibleTitles.first?.latest.poster == row.poster)
        #expect(history.visibleTitles.first?.latest.position == 302)
        history.reset(releaseID: row.releaseID)
        history.mergeRemote([row])
        #expect(history.entries.isEmpty)
    }

    @Test func yummyImportsMultipleEpisodesInOrder() throws {
        let data = Data("""
        [{"anime_id":7,"title":"Аниме","anime_url":"anime","ep_title":"3","date":1700000000,"duration":600,"end_time":590},
         {"anime_id":7,"title":"Аниме","ep_title":"4","date":1700000005,"duration":600,"end_time":45}]
        """.utf8)
        let watches = try JSONDecoder().decode([YummyAnime.Watch].self, from: data)
        let history = WatchHistory(defaults: nil)
        history.mergeRemote(watches.compactMap(\.progress))
        let record = try #require(history.progress(for: Int.min + 7))
        #expect(record.episodeNumber == 4)
        #expect(record.resumePosition(for: "yummy:episode:4") == 45)
        #expect(record.isCompleted("yummy:episode:3"))
        #expect(record.position(for: "yummy:episode:3")?.position == 590)
    }

    @Test func animeChangesOnlySupersedeUnchangedLocalPlayback() throws {
        let history = WatchHistory(defaults: nil)
        let start = Date(timeIntervalSince1970: 1750000000)
        var local = WatchProgress(releaseID: -33, title: "Тайтл", episodeID: "1", episodeNumber: 1,
                                  position: 120, duration: 900, completedEpisodeIDs: [], updatedAt: start)
        history.save(local)
        var remote = local
        remote.updatedAt = Date(timeIntervalSince1970: 0)
        remote.position = 45
        history.mergeRemote(history.observedAnimeProgress([remote], now: start.addingTimeInterval(10)))
        #expect(history.progress(for: -33)?.position == 120)
        remote.position = 400
        history.mergeRemote(history.observedAnimeProgress([remote], now: start.addingTimeInterval(20)))
        #expect(history.progress(for: -33)?.position == 400)
        local.position = 50
        local.updatedAt = start.addingTimeInterval(25)
        history.save(local)
        remote.position = 450
        history.mergeRemote(history.observedAnimeProgress([remote], now: start.addingTimeInterval(30)))
        #expect(history.progress(for: -33)?.position == 50)
    }

    @Test func animeUpdatesExcludeScheduleAndDeduplicateDubs() throws {
        func card(_ number: String) -> String {
            """
            <a href="/anime/test-48#player"><img src="https://img.animego.me/v/120x168/anime/test" alt="Тест">
            <div class="aw-meta">Серии \(number) · Студия — Сегодня</div></a>
            """
        }
        let rows = AnimeGoSearch.parseUpdates(card("55") + "<div class=\"updates-body\">" + card("2") + card("2–4") + "</section>")
        #expect(rows.count == 1)
        #expect(rows.first?.episode == 4)
        #expect(rows.first?.source?.metadata.providerID == "/anime/test-48")
    }

    @Test func alertsUseHighestAvailableEpisodeAndSkipAnnouncements() throws {
        let newest = try #require(EpisodeAlerts.latestAvailable(in: [
            CatalogEpisode(id: "a", number: 12, options: [], listedProviders: [.aniLiberty]),
            CatalogEpisode(id: "b", number: 13, options: [], listedProviders: [.yummy, .animeGo]),
            CatalogEpisode(id: "scheduled:14", number: 14, options: [])
        ]))
        #expect(newest.latest == 13)
        #expect(newest.service == "AnimeGo, YummyAnime")
    }

    @Test func externalDubsRequireOneMatchingVideo() {
        let url = URL(string: "https://example.org/a.m3u8")!
        func voice(_ id: String) -> PlaybackOption {
            var option = PlaybackOption(id: id, source: "YummyAnime", label: "Studio", location: .direct(url),
                                        provider: .yummy, studio: "Studio")
            option.yummyEpisode = 1
            return option
        }
        let extra = voice("cvh:1:1000")
        #expect(HistoryDestination(voice("cvh:2:1000").historyOption(in: [voice("yummy:456")])) == nil)
        #expect(HistoryDestination(extra.historyOption(in: [voice("yummy:456")])) == .yummy(456))
        #expect(HistoryDestination(extra.historyOption(in: [voice("yummy:456"), voice("yummy:789")])) == nil)
    }

    @Test func verticalMovementKeepsVisibleColumnAndSkipsMissingRows() {
        let rows: [FeedRow: [String]] = [.updates: ["3", "4", "5"], .recent: [], .recommendations: ["11", "12"]]
        #expect(FeedSelection.adjacentRow(from: .updates, step: 1, column: 2, visible: rows) == FeedSelection(row: .recommendations, id: "12"))
        #expect(FeedSelection.adjacentRow(from: .recommendations, step: -1, column: 1, visible: rows) == FeedSelection(row: .updates, id: "4"))
        #expect(FeedSelection.adjacentRow(from: .updates, step: -1, column: 0, visible: rows) == nil)
        #expect(FeedSelection.adjacentRow(from: .recommendations, step: 1, column: 1, visible: rows) == nil)
    }

    @Test func animeGoSlugChangePreservesNumericIdentity() {
        func title(_ path: String) -> AnimeGoTitle {
            AnimeGoTitle(path: path, title: "Тест", english: nil, year: nil, posterURL: nil)
        }
        let saved = title("/anime/old-42")
        let current = title("/anime/new-42")
        let unrelated = title("/anime/old-142")
        #expect(saved.canonicalMatch(in: [unrelated, current])?.id == current.id)
        #expect(saved.canonicalMatch(in: [unrelated, title("https://example.org/anime/old-42")]) == nil)
    }
}

extension PlaybackIntegrationTests {
    @Test func silenceExcludesPlayerAndRequiresKnownProcess() throws {
        #expect(PlaybackSilence.description(excluding: kAudioObjectUnknown) == nil)
        let tap = try #require(PlaybackSilence.description(excluding: 42))
        #expect(tap.isExclusive)
        #expect(tap.isPrivate)
        #expect(tap.processes == [42])
        #expect(tap.muteBehavior == .muted)
    }
}

extension PlaybackIntegrationTests {
    @Test func repeatedLibertyPositionsDoNotPromoteOldEpisodes() throws {
        let suite = "Smotri.recent." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let local = WatchProgress(releaseID: 1, title: "Сериал", episodeID: "11", episodeNumber: 11,
                                  position: 240, duration: 1460, completedEpisodeIDs: ["7"], updatedAt: .now,
                                  episodePositions: ["7": .init(position: 1315.9025, duration: 1460)])
        let recent = WatchProgress(releaseID: -2, title: "Другой", episodeID: "1", episodeNumber: 1,
                                   position: 31, duration: 1450, completedEpisodeIDs: [],
                                   updatedAt: local.updatedAt.addingTimeInterval(10))
        var echo = WatchProgress(releaseID: 1, title: local.title, episodeID: "7", episodeNumber: 7,
                                 position: 1315.90, duration: 1460, completedEpisodeIDs: ["7"],
                                 updatedAt: local.updatedAt.addingTimeInterval(20))
        var stale = echo
        stale.importSession = "test"
        stale.localBeforeImport = try JSONEncoder().encode(local)
        defaults.set(try JSONEncoder().encode([stale, recent]), forKey: "watchProgress.v1")
        let history = WatchHistory(defaults: defaults)
        #expect(history.visibleTitles.map(\.id) == [-2, 1])
        history.mergeRemote([echo], session: "test")
        #expect(history.visibleTitles.map(\.id) == [-2, 1])
        #expect(history.progress(for: 1)?.episodeID == "11")
        echo.position = 1340
        history.mergeRemote([echo], session: "test")
        #expect(history.visibleTitles.first?.id == 1)
        #expect(history.progress(for: 1)?.position == 1340)
    }
}
