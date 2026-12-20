import Foundation
import Network
import Testing
@testable import Smotri

@MainActor
struct UnifiedPlaybackModelTests {
    @Test func hidesGroupedHistoryUntilAProviderRecordsNewProgress() throws {
        let suite = "SmotriTests.historyVisibility.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = WatchHistory(defaults: defaults)
        let lastPlayed = Date().addingTimeInterval(-60)
        let liberty = WatchProgress(releaseID: 1, title: "Пример тайтла", episodeID: "one", episodeNumber: 1,
                                    position: 42, duration: 100, completedEpisodeIDs: [], updatedAt: lastPlayed)
        let yummy = WatchProgress(releaseID: Int.min + 1, title: liberty.title, episodeID: "one", episodeNumber: 1,
                                  position: 45, duration: 100, completedEpisodeIDs: [], updatedAt: lastPlayed,
                                  source: "YummyAnime", sourceID: "1")
        history.save(liberty)
        history.save(yummy)

        let grouped = try #require(history.visibleTitles.first)
        #expect(grouped.records.count == 2)
        history.hide(grouped)
        #expect(history.visibleTitles.isEmpty)
        #expect(history.progress(for: liberty.releaseID)?.position == 42)

        let reopened = WatchHistory(defaults: defaults)
        reopened.save(liberty, restoreVisibility: false)
        #expect(reopened.visibleTitles.isEmpty)
        var resumed = yummy
        resumed.position = 46
        resumed.updatedAt = Date()
        reopened.save(resumed)
        #expect(reopened.visibleTitles.first?.records.count == 2)
        #expect(reopened.visibleTitles.first?.latest.position == 46)
    }

    @Test func episodeAlertsDoNotRepeatAfterAnOlderProviderResponse() {
        var saved = EpisodeAlerts.Snapshot(latest: 8, finished: false)
        #expect(saved.record(.init(latest: 7, finished: true)) == nil)
        #expect(!saved.finished)
        #expect(saved.record(.init(latest: 8, finished: false)) == nil)
        #expect(saved.record(.init(latest: 9, finished: false)) == 9)
        #expect(saved.record(.init(latest: 9, finished: true)) == nil)
        #expect(saved.finished)
    }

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

    @Test func voiceMenuUsesOneStudioAndPrefersNativeThenWeb() throws {
        let url = try #require(URL(string: "https://example.test/video.m3u8"))
        let page = try #require(URL(string: "https://old.yummyani.me/catalog/item/test-title"))
        let embed = try #require(URL(string: "https://kodik.info/player"))
        let native = PlaybackOption(id: "n", source: "YummyAnime", label: "AniDUB", location: .direct(url))
        let web = PlaybackOption(id: "w", source: "YummyAnime", label: "AniDUB",
            location: .website(.init(provider: .yummy, pageURL: page, episode: 1, studio: "AniDUB", player: "Плеер Kodik", embedURL: embed)))
        let duplicate = PlaybackOption(id: "w2", source: "YummyAnime", label: "AniDUB",
            location: .website(.init(provider: .yummy, pageURL: page, episode: 1, studio: "AniDUB", player: "Kodik", embedURL: embed)))
        let groups = playbackVoiceGroups([web, duplicate, native])
        #expect(groups.count == 1)
        let group = try #require(groups.first)
        #expect(group.variants.count == 3)
        #expect(web.playerName == "Kodik")
        #expect(group.preferredOption(failedIDs: [], verifiedIDs: [])?.id == "n")
        #expect(group.preferredOption(failedIDs: ["n"], verifiedIDs: [])?.id == "w")
        #expect(group.preferredOption(failedIDs: ["n", "w", "w2"], verifiedIDs: []) == nil)
        #expect(group.sourceMenuOptions(failedIDs: ["w"], verifiedIDs: []).map(\.id) == ["w2", "n"])
    }

    @Test func preservesHistoryVoiceFormat() throws {
        let url = try #require(URL(string: "https://example.test/video.m3u8"))
        let option = PlaybackOption(id: "yummy:42", source: "YummyAnime", label: "Studio · CVH", location: .direct(url))
        #expect(option.historyVoice == "YummyAnime · Studio · CVH")
        #expect(option.studio == "Studio")
        #expect(option.quality == nil)
    }

    @Test func playerMenuShowsAniLibertyEvenWhenAnotherStudioIsSelected() throws {
        let url = try #require(URL(string: "https://example.test/video.m3u8"))
        let yummyStudio = PlaybackOption(id: "yummy", source: "YummyAnime", label: "Другой голос · Kodik",
                                          location: .direct(url), upstreamPlayer: "Kodik")
        let yummyLiberty = PlaybackOption(id: "yummy-liberty", source: "YummyAnime", label: "AniLiberty · CVH",
                                           location: .direct(url))
        let native = PlaybackOption(id: "liberty", source: "AniLiberty", label: "1080p", location: .direct(url))
        let groups = playbackVoiceGroups([yummyStudio, yummyLiberty, native])
        let selected = try #require(groups.first { $0.variants.contains(yummyStudio) })
        let menu = nativePlayerMenuGroups(for: groups, selected: selected, failedIDs: [], verifiedIDs: [])
        #expect(menu.map { $0.variants.map(\.id) } == [["yummy"], ["liberty", "yummy-liberty"]])
        let yummyOnly = playbackVoiceGroups([yummyStudio, yummyLiberty])
        #expect(nativePlayerMenuGroups(for: yummyOnly, selected: selected, failedIDs: [], verifiedIDs: [])
            .flatMap(\.variants).allSatisfy { $0.providerID == .yummy })
    }

    @Test func groupsLegacyHistoryRecordsBySeasonWithoutDiscardingSourceProgress() {
        func record(_ id: Int, _ title: String, _ date: Double, source: String? = nil,
                    year: Int? = nil, shikimori: Int? = nil) -> WatchProgress {
            WatchProgress(releaseID: id, title: title, episodeID: "episode-\(id)", episodeNumber: 1,
                          position: date, duration: 100, completedEpisodeIDs: [],
                          updatedAt: Date(timeIntervalSince1970: date), source: source,
                          titleYear: year, shikimoriID: shikimori)
        }
        let first = record(9265, "Восхождение в тени!", 1)
        let second = record(9534, "Восхождение в тени! 2", 3)
        let yummy = record(Int.min + 10619, "Восхождение в тени! 2", 2, source: "YummyAnime")
        #expect(WatchHistoryTitle.group([first, second, yummy]).map { $0.records.map(\.id) }
            == [[second.id, yummy.id], [first.id]])
        #expect(WatchHistoryTitle.group([second, yummy]).first?.records.last?.position == 2)

        let olderEdition = record(7777, second.title, 4)
        #expect(WatchHistoryTitle.group([second, olderEdition, yummy]).count == 3)
        let dated = record(second.id, second.title, 3, year: 2023, shikimori: 1)
        let remake = record(yummy.id, yummy.title, 3, source: "YummyAnime", year: 2025, shikimori: 2)
        #expect(WatchHistoryTitle.group([dated, remake]).count == 2)
    }

    @Test func episodeLabelsIgnoreProviderNames() throws {
        let first = try JSONDecoder().decode(Episode.self, from: Data(#"{"id":"e","ordinal":12,"name":"Название с сайта"}"#.utf8))
        let second = try JSONDecoder().decode(Episode.self, from: Data(#"{"id":"special","ordinal":12.5,"name":"Special"}"#.utf8))
        #expect(first.catalogEpisode.displayTitle == "Серия 12")
        #expect(second.catalogEpisode.displayTitle == "Серия 12,5")
        let animeGo = CatalogEpisode(id: "animego:12", number: 12, options: [])
        let yummy = CatalogEpisode(id: "yummy:12", number: 12, options: [])
        #expect(animeGo.displayTitle == first.catalogEpisode.displayTitle)
        #expect(yummy.displayTitle == first.catalogEpisode.displayTitle)
        #expect(mergeCatalogEpisodes(primary: [animeGo], additional: [first.catalogEpisode]).first?.displayTitle == "Серия 12")
    }

    @Test func allBookmarksIsAFilterNotAStoredCategory() {
        #expect(BookmarkFilter.options.first == .all)
        #expect(BookmarkFilter.options.count == BookmarkCategory.allCases.count + 1)
        #expect(!BookmarkCategory.allCases.contains { $0.rawValue == "Все" })
        for category in BookmarkCategory.allCases {
            #expect(BookmarkFilter.all.includes(category))
            #expect(BookmarkFilter.category(category).includes(category))
            #expect(BookmarkFilter.category(category).includes(.favorites) == (category == .favorites))
        }
    }

    @Test func latestReleaseMetadataDoesNotRequireFullEpisodeList() throws {
        let json = #"{"id":42,"name":{"main":"Test"},"genres":[{"name":"Приключения"}],"latest_episode":{"ordinal":11,"name":"Ignored"}}"#
        let release = try JSONDecoder().decode(Release.self, from: Data(json.utf8))
        #expect(release.genreNames == ["Приключения"])
        #expect(release.latestEpisodeNumber == 11)
        #expect(release.episodes == nil)
        #expect(episodeDisplayTitle(release.latestEpisodeNumber ?? 0) == "Серия 11")
    }

    @Test func referencePlayerLayoutAndTimelineBounds() {
        #expect(SmotriTheme.playerInset == 32)
        #expect(SmotriTheme.playerDrawerWidth == 400)
        #expect(SmotriTheme.playerPlaySize == 90)
        #expect(SmotriTheme.playerSpeeds == [2, 1.75, 1.5, 1.25, 1, 0.75, 0.5])
        #expect(SmotriTheme.playbackFraction(50, maximum: 200) == 0.25)
        #expect(SmotriTheme.playbackFraction(-1, maximum: 200) == 0)
        #expect(SmotriTheme.playbackFraction(300, maximum: 200) == 1)
        #expect(SmotriTheme.playbackFraction(10, maximum: 0) == 0)
        #expect(SmotriTheme.playbackFraction(.nan, maximum: 200) == 0)
        #expect(SmotriTheme.playbackValue(0.75, maximum: 200) == 150)
        #expect(SmotriTheme.playbackValue(1.5, maximum: 200) == 200)
        #expect(SmotriTheme.playbackValue(-0.2, maximum: 200) == 0)
    }

    @Test func canonicalStudioLabelsAndFallbackPolicy() throws {
        #expect(dubbingDisplayName("Озвучка AniLibria · Плеер CVH") == "AniLiberty")
        #expect(dubbingDisplayName("озвучка:  АниСтар") == "AniStar")
        #expect(dubbingDisplayName(" ANIDUB ") == "AniDUB")
        #expect(dubbingDisplayName("Другая студия · Плеер CVH") == "Другая студия")
        let url = try #require(URL(string: "https://example.test/video.m3u8"))
        let a = PlaybackOption(id: "aniliberty:a", source: "AniLiberty", label: "1080p", location: .direct(url))
        let b = PlaybackOption(id: "aniliberty:b", source: "AniLiberty", label: "720p", location: .direct(url))
        let c = PlaybackOption(id: "animego:c", source: "AnimeGo", label: "AniStar", location: .direct(url))
        #expect(playbackCandidates(preferred: a, options: [a,b,c], failedIDs: [a.id], allowOtherVoices: true) == [b,c])
        #expect(playbackCandidates(preferred: a, options: [a,b,c], failedIDs: [a.id], allowOtherVoices: false) == [b])
    }

    @Test func catalogFiltersAndBackSwipePolicy() {
        let filter = CatalogFilter(genres: [5, 2], fromYear: 2020, toYear: 2026, popular: true)
        let query = Dictionary(uniqueKeysWithValues: filter.query(page: 2).map { ($0.name, $0.value ?? "") })
        #expect(query["page"] == "2")
        #expect(query["f[genres]"] == "2,5")
        #expect(query["f[sorting]"] == "RATING_DESC")
        #expect(query["f[years][from_year]"] == "2020")
        #expect(query["f[years][to_year]"] == "2026")
        #expect(BackSwipeHandler.qualifies(horizontal: 90, vertical: 10, horizontalScrollView: false))
        #expect(!BackSwipeHandler.qualifies(horizontal: 90, vertical: 10, horizontalScrollView: true))
        #expect(!BackSwipeHandler.qualifies(horizontal: 90, vertical: 80, horizontalScrollView: false))
        #expect(!BackSwipeHandler.qualifies(horizontal: -90, vertical: 0, horizontalScrollView: false))
    }

    @Test func searchRelevancePrefersExactTitleAcrossProviders() {
        let query = "Восхождение в тени"
        let exact = titleSearchScore(query: query, names: ["Восхождение в тени!"])
        let sequel = titleSearchScore(query: query, names: ["Восхождение в тени! 2"])
        let spinOff = titleSearchScore(query: query, names: ["Восхождение в тени: Мини-аниме!"])
        let unrelated = titleSearchScore(query: query, names: ["Охотник"])
        #expect(exact == 10000)
        #expect(exact > sequel)
        #expect(exact > spinOff)
        #expect(sequel > unrelated)
        #expect(titleSearchScore(query: "Kage no Jitsuryokusha ni Naritakute", names: ["Восхождение в тени!", "Kage no Jitsuryokusha ni Naritakute!"]) == 10000)
        #expect(titleSearchScore(query: "Восхождение в тени 2", names: ["Восхождение в тени! 2"]) > titleSearchScore(query: "Восхождение в тени 2", names: ["Восхождение в тени!"]))
    }

    @Test func searchGroupsDuplicateProvidersAndPreservesSeasons() throws {
        let native = Release(id: 9265, shikimori: nil, name: .init(main: "Восхождение в тени!", english: nil), year: 2022, poster: nil, description: nil, episodes: nil)
        let yummy = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":42,"anime_url":"sample","title":"Восхождение в тени!","year":2022}"#.utf8))
        let sequel = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":43,"anime_url":"sample2","title":"Восхождение в тени! 2","year":2023}"#.utf8))
        let mini = Release(id: 9266, shikimori: nil, name: .init(main: "Восхождение в тени: Мини-аниме!", english: nil), year: 2022, poster: nil, description: nil, episodes: nil)
        let miniYummy = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":44,"anime_url":"mini","title":"Восхождение в тени: Мини-аниме!"}"#.utf8))
        let groups = groupedSearchSuggestions([.yummy(yummy), .liberty(mini), .yummy(miniYummy), .yummy(sequel), .liberty(native)], query: "восхождение в тени")
        #expect(groups.count == 3)
        #expect(groups.first?.primary.id == "liberty:9265")
        #expect(groups.first?.members.count == 2)
        #expect(groups.first?.providersLabel == "AniLiberty · YummyAnime")
        #expect(groups.contains { $0.primary.id == "liberty:9266" && $0.members.count == 2 })
        #expect(groups.contains { $0.primary.id == "yummy:43" && $0.members.count == 1 })
    }

    @Test func searchDoesNotMergeAmbiguousRemakesOrConflictingIDs() throws {
        let one = Release(id: 1, shikimori: .init(id: 10), name: .init(main: "Одинаковое название", english: nil), year: 2000, poster: nil, description: nil, episodes: nil)
        let two = Release(id: 2, shikimori: .init(id: 20), name: one.name, year: 2020, poster: nil, description: nil, episodes: nil)
        let unknown = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":42,"anime_url":"sample","title":"Одинаковое название"}"#.utf8))
        let conflict = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":43,"anime_url":"sample2","title":"Одинаковое название","year":2000,"remote_ids":{"shikimori_id":99}}"#.utf8))
        #expect(groupedSearchSuggestions([.liberty(one), .liberty(two), .yummy(unknown)], query: one.name.main).count == 3)
        #expect(groupedSearchSuggestions([.liberty(one), .yummy(conflict)], query: one.name.main).count == 2)
    }

    @Test func searchQueryVariantsPreserveSeasonAndNormalizeCase() {
        #expect(releaseSearchQueries("восхождение в тени! 2") == ["восхождение в тени! 2", "Восхождение в тени! 2"])
        #expect(releaseSearchQueries("восхождение в тени!") == ["восхождение в тени!", "Восхождение в тени", "восхождение в тени"])
    }

    @Test func confirmedNativeRouteDoesNotDependOnDisplayRanking() throws {
        var native = Release(id: 9265, shikimori: nil, name: .init(main: "Восхождение в тени!", english: nil), year: 2022, poster: nil, description: nil, episodes: nil)
        native.alias = "kage-no-jitsuryokusha-ni-naritakute"
        let external = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":42,"anime_url":"kage-no-jitsuryokusha-ni-naritakute","title":"Восхождение в тени!"}"#.utf8))
        #expect(matchesYummy(native, external))
        let group = GroupedSearchSuggestion(primary: .yummy(external), members: [.yummy(external), .liberty(native)])
        #expect(group.playbackPrimary.id == "liberty:9265")
        let wrongYear = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":43,"anime_url":"kage-no-jitsuryokusha-ni-naritakute","title":"Восхождение в тени!","year":2023}"#.utf8))
        #expect(!matchesYummy(native, wrongYear))
    }

    @Test func nativeDetail404IsNotHiddenByCachedEpisode() async throws {
        let json = #"{"id":9265,"name":{"main":"Восхождение в тени!"},"episodes":[{"id":"e","ordinal":1,"hls_720":"https://example.test/video.m3u8"}]}"#
        let release = try JSONDecoder().decode(Release.self, from: Data(json.utf8))
        var ids: [Int] = []
        do {
            _ = try await CatalogPlaybackAPI.nativeEpisodes(for: release, fetchDetail: { id in
                ids.append(id)
                throw NSError(domain: "AniLiberty.HTTP", code: 404)
            })
            Issue.record("A 404 must not be hidden by old streams")
        } catch {
            #expect((error as NSError).code == 404)
        }
        #expect(ids == [9265])
    }

    @Test func nativeAvailabilityFlagsPreventPlayback() async throws {
        for flag in ["is_blocked_by_geo", "is_blocked_by_copyrights"] {
            let json = #"{"id":9265,"name":{"main":"Test"},"\#(flag)":true}"#
            let release = try JSONDecoder().decode(Release.self, from: Data(json.utf8))
            var called = false
            do {
                _ = try await CatalogPlaybackAPI.nativeEpisodes(for: release, fetchDetail: { _ in
                    called = true
                    return release
                })
                Issue.record("Explicit provider restriction was ignored")
            } catch {
                #expect((error as NSError).domain == release.availabilityError?.domain)
            }
            #expect(!called)
        }
    }

    @Test func nativeRequestExplicitlyAcceptsJSON() throws {
        let request = try AniAPI.makeRequest("/anime/releases/9265", fresh: true)
        #expect(request.url?.absoluteString == "https://api.anilibria.app/api/v1/anime/releases/9265")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test func htmlAndJSONErrorsRetainActualStatus() throws {
        let url = try #require(URL(string: "https://api.anilibria.app/api/v1/anime/releases/9265"))
        for mime in ["text/html", "application/json"] {
            let response = try #require(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil,
                                                       headerFields: ["Content-Type": mime]))
            do {
                try AniAPI.validateResponse(response, path: "/anime/releases/9265")
                Issue.record("404 must fail")
            } catch {
                let code = error as NSError
                #expect(code.domain == "AniLiberty.HTTP")
                #expect(code.code == 404)
                #expect(code.userInfo["AniLibertyResponseType"] as? String == mime)
            }
        }
        let html = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                               headerFields: ["Content-Type": "text/html"]))
        do {
            try AniAPI.validateResponse(html, path: "/anime/releases/9265")
            Issue.record("HTML must not be decoded as release JSON")
        } catch {
            #expect((error as NSError).domain == "AniLiberty.UnexpectedHTML")
        }
    }

    @Test func retainsBrowserOnlyEpisodesWithoutCreatingFakeNativeStreams() throws {
        let json = #"[{"video_id":1,"number":"1","iframe_url":"https://player.example.test/1","data":{"dubbing":"AniLibria","player":"Kodik"}},{"video_id":2,"number":"2","iframe_url":"https://ru.yummyani.me/iframeCVH.html?episode=2","data":{"dubbing":"AniLibria","player":"CVH"}}]"#
        let videos = try JSONDecoder().decode([YummyVideo].self, from: Data(json.utf8))
        let episodes = yummyCatalogEpisodes(videos)
        #expect(episodes.map(\.number) == [1, 2])
        #expect(episodes.first?.options.count == 1)
        #expect(episodes.first?.options.first?.isNative == false)
        #expect(episodes.first?.webPlayerLabels == ["AniLibria · Kodik"])
        #expect(episodes.last?.options.count == 1)
        let native = CatalogEpisode(id: "native", number: 1, options: [])
        #expect(mergeCatalogEpisodes(primary: [native], additional: episodes).first?.webPlayerLabels == ["AniLibria · Kodik"])
    }

    @Test func yummyVideoDecodesAlternateProviderMetadataFormats() throws {
        // Shapes documented by the official YummyAnime Lampa plugin's
        // anonymized tests/fixtures/yani-api/videos.json fixture.
        let json = #"[{"video_id":50001,"number":"1","iframe_url":"https://kodik.example/serial/10001/episode/1","data":{"dubbing":"Studio Example","player":"Kodik"}},{"video_id":50002,"number":"1","url":"https://video.example/shell.php?videoid=900001","data":{"dubbing":"Studio Example","player":"Sibnet"}},{"video_id":50003,"index":2,"player_url":"https://alloha.example/embed/10001/2","data":{"translation":"Subtitles Team","player":"Alloha"}},{"id":50004,"episode":3,"data":"{\"dubbing\":\"Studio\",\"player\":\"Kodik\",\"iframe_url\":\"https://kodik.example/episode/3\"}"}]"#
        let videos = try JSONDecoder().decode([YummyVideo].self, from: Data(json.utf8))
        #expect(videos.map(\.episode) == [1, 1, 2, 3])
        #expect(videos.allSatisfy { $0.url != nil })
        #expect(videos.allSatisfy { $0.playbackOption == nil })
        let episodes = yummyCatalogEpisodes(videos)
        #expect(episodes.count == 3)
        #expect(episodes.first?.webPlayerLabels == ["Studio Example · Kodik", "Studio Example · Sibnet"])
        #expect(episodes.last?.webPlayerLabels == ["Studio · Kodik"])
    }

    @Test func unifiedWebAndNativeVariantsKeepVoiceAndEpisodeIdentity() throws {
        let json = #"[{"video_id":1,"number":"1","iframe_url":"https://player.example.test/1","data":{"dubbing":"AniDUB","player":"Kodik"}},{"video_id":2,"number":"1","iframe_url":"https://ru.yummyani.me/iframeCVH.html?episode=1","data":{"dubbing":"AniDUB","player":"CVH"}}]"#
        let videos = try JSONDecoder().decode([YummyVideo].self, from: Data(json.utf8))
        let page = try #require(URL(string: "https://old.yummyani.me/catalog/item/test-title"))
        let episode = try #require(yummyCatalogEpisodes(videos, pageURL: page).first)
        let groups = playbackVoiceGroups(episode.options)
        #expect(groups.count == 1)
        #expect(groups.first?.name == "AniDUB")
        #expect(groups.first?.variants.count == 2)
        let web = try #require(episode.options.first { !$0.isNative })
        #expect(web.webReference?.episode == 1)
        #expect(web.webReference?.player == "Kodik")
        #expect(web.webReference?.canOpen == true)
        #expect(web.engine == .providerWebsite)
        #expect(web.providerID == .yummy)
        #expect(web.studio == "AniDUB")
        #expect(episode.options.first(where: { $0.isNative })?.engine == .cvh)
        #expect(playbackCandidates(preferred: web, options: episode.options, failedIDs: [], allowOtherVoices: true).isEmpty)
    }

    @Test func providerWebVariantKeepsActualAdvertisedEmbedWithoutInventingStream() throws {
        let json = #"[{"video_id":1,"number":"6","iframe_url":"https://kodik.info/serial/example","data":{"dubbing":"AniDUB","player":"Kodik"}},{"video_id":2,"number":"6","iframe_url":"https://kodik.info.evil.test/serial/example","data":{"dubbing":"Studio","player":"Kodik"}}]"#
        let videos = try JSONDecoder().decode([YummyVideo].self, from: Data(json.utf8))
        let page = try #require(URL(string: "https://old.yummyani.me/catalog/item/test-title"))
        let episode = try #require(yummyCatalogEpisodes(videos, pageURL: page).first)
        let known = try #require(episode.options.first { $0.studio == "AniDUB" })
        let unknown = try #require(episode.options.first { $0.studio == "Studio" })
        #expect(known.engine == .providerEmbed)
        #expect(known.webReference?.playableEmbedURL == videos[0].url)
        #expect(known.webReference?.episode == 6)
        #expect(unknown.engine == .providerWebsite)
        #expect(unknown.webReference?.playableEmbedURL == nil)
        #expect(unknown.webReference?.embedURL == videos[1].url)
        #expect(unknown.webReference?.playablePageURL == page)
        #expect(!isKnownProviderEmbed(try #require(URL(string: "http://kodik.info/player"))))
        #expect(!isKnownProviderEmbed(try #require(URL(string: "https://user@kodik.info/player"))))
    }

    @Test func browserFallbackUsesOnlyProviderTitlePage() throws {
        let good = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":1,"anime_url":"voshozhdenie-v-teni-2026-12-03","title":"Test"}"#.utf8))
        #expect(good.pageURL?.absoluteString == "https://old.yummyani.me/catalog/item/voshozhdenie-v-teni-2026-12-03")
        let bad = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":1,"anime_url":"../other?token=secret","title":"Test"}"#.utf8))
        #expect(bad.pageURL == nil)
    }

    @Test func websiteAccountNavigationStaysOnProviderOrigin() throws {
        for raw in ["https://old.yummyani.me/", "https://old.yummyani.me/account", "https://old.yummyani.me/catalog/item/test"] {
            #expect(isYummyWebsiteOrigin(try #require(URL(string: raw))))
        }
        for raw in ["http://old.yummyani.me/", "https://old.yummyani.me.evil.test/", "https://user@old.yummyani.me/", "https://old.yummyani.me:8443/"] {
            #expect(!isYummyWebsiteOrigin(try #require(URL(string: raw))))
        }
    }

    @Test func inAppProviderPageAcceptsOnlyKnownHTTPSReleasePages() throws {
        for raw in ["https://old.yummyani.me/catalog/item/test-title", "https://old.yummyani.me:443/catalog/item/test-title?episode=1"] {
            #expect(isYummyProviderPage(try #require(URL(string: raw))))
        }
        for raw in ["http://old.yummyani.me/catalog/item/test", "https://old.yummyani.me.example.test/catalog/item/test",
                    "https://other.example.test/catalog/item/test", "https://old.yummyani.me:444/catalog/item/test",
                    "https://user:pass@old.yummyani.me/catalog/item/test", "https://old.yummyani.me/catalog/item/test/other"] {
            #expect(!isYummyProviderPage(try #require(URL(string: raw))))
        }
    }

    @Test func prefersDirectMediaOverWebPage() throws {
        let json = #"{"id":9,"number":1,"iframe_url":"https://kodik.info/page","hls_url":"https://cdn.yani.tv/video.m3u8"}"#
        let video = try JSONDecoder().decode(YummyVideo.self, from: Data(json.utf8))
        #expect(video.playbackOption?.isNative == true)
        #expect(video.url?.host == "cdn.yani.tv")
        #expect(!YummyVideo.isMedia(URL(string:"https://yani.tv.example.com/video.mp4")!))
    }

    @Test func yummyKodikExposesNativeQualityResolverForConfirmedEmbed() throws {
        let json = #"{"video_id":9,"number":"1","iframe_url":"https://kodikplayer.com/seria/1/example/720p","data":{"dubbing":"AniDUB","player":"Kodik"}}"#
        let video = try JSONDecoder().decode(YummyVideo.self, from: Data(json.utf8))
        let page = try #require(URL(string: "https://old.yummyani.me/catalog/item/example"))
        let option = try #require(video.unifiedOption(pageURL: page, episode: 1))
        #expect(option.engine == .kodik)
        #expect(option.providerID == .yummy)
        #expect(video.unifiedOption(pageURL: nil, episode: 1)?.isNative == false)
    }

    @Test func yummyAniBoomUsesItsOwnConfirmedCatalogueContext() throws {
        let json = #"{"id":10,"number":1,"iframe_url":"https://aniboom.one/example","data":{"dubbing":"Example Studio","player":"AniBoom"}}"#
        let video = try JSONDecoder().decode(YummyVideo.self, from: Data(json.utf8))
        let page = try #require(URL(string: "https://old.yummyani.me/catalog/item/example"))
        let option = try #require(video.unifiedOption(pageURL: page, episode: 1))
        #expect(option.isNative)
        #expect(option.engine == .aniBoom)
        #expect(option.providerID == .yummy)
        guard case .deferred(let reference) = option.location else {
            Issue.record("Expected native reference")
            return
        }
        let voice = AnimeGoVoice(name: option.label, embedURL: reference.url, source: option.source)
        let request = try AnimeGoAPI.aniBoomRequest(for: voice, catalogPage: reference.catalogPage)
        #expect(request.value(forHTTPHeaderField: "Referer") == "https://old.yummyani.me/")
        #expect(video.unifiedOption(pageURL: nil, episode: 1)?.isNative == false)
    }

    @Test func explicitDirectMediaWinsOverCVHReferenceForSameRecord() throws {
        let json = #"{"id":10,"number":1,"iframe_url":"https://ru.yummyani.me/iframeCVH.html?anime_id=1&episode=1","data":{"dubbing":"SHIZA Project","player":"CVH","hls_url":"https://cdn.yani.tv/video.m3u8"}}"#
        let video = try JSONDecoder().decode(YummyVideo.self, from: Data(json.utf8))
        #expect(video.playbackOption?.engine == .directMedia)
        #expect(video.playbackOption?.studio == "SHIZA Project")
        #expect(video.url?.absoluteString == "https://cdn.yani.tv/video.m3u8")
    }

    @Test func playbackErrorsDistinguishProviderFlagFromRegionDenial() {
        let cvh = playbackFailureSummary(error: "CVH.RegionUnavailable", diagnostics: [])
        #expect(cvh.contains("флаг 5"))
        #expect(cvh.contains("Нельзя подтвердить"))
        #expect(playbackFailureSummary(error: "AniLiberty.RegionUnavailable", diagnostics: []).contains("AniLiberty сообщает"))
        #expect(playbackFailureSummary(error: "404", diagnostics: []).contains("Возможны"))
    }

    @Test func cvhUsesFreshUncachedSessions() {
        let first = CVHPlaybackAPI.freshSession()
        let second = CVHPlaybackAPI.freshSession()
        defer { first.invalidateAndCancel(); second.invalidateAndCancel() }
        #expect(first !== second)
        #expect(first.configuration.urlCache == nil)
        #expect(first.configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test func findsStudiosMissingFromCatalogForExactEpisode() throws {
        let json = #"{"items":[{"episode":1,"vkId":"11","voiceStudio":"A"},{"episode":1,"vkId":"12","voiceStudio":"B"},{"episode":1,"vkId":"12","voiceStudio":"B"},{"episode":2,"vkId":"13","voiceStudio":"C"}]}"#
        let list = try JSONDecoder().decode(CVHPlaybackAPI.Playlist.self, from: Data(json.utf8))
        let url = try #require(URL(string:"https://ru.yummyani.me/iframeCVH.html?anime_id=1&episode=1&dubbing_code=A"))
        let first = PlaybackOption(id:"a", source:"YummyAnime", label:"A", location:.embedded(url))
        let extra = CVHPlaybackAPI.voices(in:list, reference:url, episode:1, existing:[first])
        #expect(extra.map(\.studio) == ["B"])
        #expect(extra.allSatisfy { $0.isNative })
    }

    @Test func rejectsInvalidNativeStreamURL() throws {
        let json = #"{"id":"e","ordinal":1,"hls_480":"http://example.test/video.m3u8","hls_720":"https://example.test/video.m3u8"}"#
        let episode = try JSONDecoder().decode(Episode.self, from: Data(json.utf8))
        #expect(episode.catalogEpisode.options.map(\.label) == ["720p"])
    }
}
