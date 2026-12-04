import Foundation
import Network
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

    @Test func cvhRestrictionSummaryIsNotHiddenByMissingAniLibertyRelease() {
        let result = playbackFailureSummary(error: "CVH.RegionUnavailable (5)", diagnostics: ["AniLiberty.HTTP (404)"], webPlayers: ["Kodik"], hasWebsite: true)
        #expect(result.contains("CVH"))
        #expect(result.contains("региональном"))
    }

    @Test func availabilitySummaryDistinguishesConfirmedRestrictionFrom404() {
        let missing = playbackFailureSummary(error: "AniLiberty.HTTP (404)", diagnostics: [], webPlayers: [], hasWebsite: false)
        #expect(missing.contains("может"))
        let restricted = playbackFailureSummary(error: "error", diagnostics: ["AniLiberty.RegionUnavailable (1)"], webPlayers: [], hasWebsite: false)
        #expect(restricted.contains("сообщает"))
        let web = playbackFailureSummary(error: "CVH.Playlist.NoUniqueEpisodeStudio (2)", diagnostics: [], webPlayers: ["Kodik"], hasWebsite: true)
        #expect(web.contains("веб-плееров"))
    }

    @Test func happFallbackNeverUsesProxyAfterSuccessfulSystemRequest() async throws {
        var calls: [AniRequestRoute] = []
        let (value, route) = try await HappMetadataFallback.load(enabled: true) { route in
            calls.append(route)
            return 42
        }
        #expect(value == 42)
        #expect(route == .system)
        #expect(calls == [.system])
    }

    @Test func happFallbackRetriesOnlyTheFailedRequest() async throws {
        var calls: [AniRequestRoute] = []
        let (value, route) = try await HappMetadataFallback.load(enabled: true) { route in
            calls.append(route)
            if route == .system { throw NSError(domain: "AniLiberty.HTTP", code: 404) }
            return 9265
        }
        #expect(value == 9265)
        #expect(route == .happ)
        #expect(calls == [.system, .happ])
    }

    @Test func happFallbackRespectsDisabledAndExplicitDenials() async throws {
        for (enabled, status) in [(false, 404), (true, 401), (true, 403), (true, 429), (true, 451)] {
            var calls: [AniRequestRoute] = []
            do {
                let _: (Int, AniRequestRoute) = try await HappMetadataFallback.load(enabled: enabled) { route in
                    calls.append(route)
                    throw NSError(domain: "AniLiberty.HTTP", code: status)
                }
                Issue.record("Unexpected retry")
            } catch {
                #expect((error as NSError).code == status)
            }
            #expect(calls == [.system])
        }
        #expect(!HappMetadataFallback.canRetry(NSError(domain: "AniLiberty.RegionUnavailable", code: 1)))
        #expect(!HappMetadataFallback.canRetry(NSError(domain: "AniLiberty.CopyrightUnavailable", code: 1)))
    }

    @Test func happProxyUsesAnIsolatedSession() {
        for socks in [false, true] {
            let config = HappProxySettings.configuration(socks: socks)
            #expect(config.proxyConfigurations.count == 1)
            #expect(config.proxyConfigurations.first?.allowFailover == false)
            #expect(config.httpShouldSetCookies == false)
            #expect(config.urlCredentialStorage == nil)
        }
    }

    @Test func diagnosticsRetainDiscoveryWhenNoNativeOptionExists() {
        let report = makePlaybackDiagnosticReport(error: "Нет вариантов", discovery: [
            "Happ: включён", "Happ: результатов 1, точных названий 1, подтверждённых соответствий 0"
        ], providers: "", optionCount: 0, viaHapp: false)
        #expect(report.contains("Нативных вариантов: 0"))
        #expect(report.contains("Happ: включён"))
        #expect(report.contains("подтверждённых соответствий 0"))
        #expect(report.contains("Маршрут AVPlayer: системный"))
    }

    @Test func selectedReleaseProbeDoesNotMistakeSearchSuccessForReleaseAccess() async throws {
        var calls: [AniRequestRoute] = []
        do {
            _ = try await HappProxySettings.probeRelease(id: 9265, enabled: true) { route in
                calls.append(route)
                throw NSError(domain: "AniLiberty.HTTP", code: 404)
            }
            Issue.record("Expected failure for this release")
        } catch {
            let report = HappProxySettings.releaseProbeFailure(error)
            #expect(report.contains("Системный: AniLiberty.HTTP (404)"))
            #expect(report.contains("Резервный: AniLiberty.HTTP (404)"))
        }
        #expect(calls == [.system, .happ])
    }

    @Test func selectedReleaseProbeUsesDirectRouteWhenAvailable() async throws {
        let release = try JSONDecoder().decode(Release.self, from: Data(#"{"id":9265,"name":{"main":"Test"}}"#.utf8))
        var calls: [AniRequestRoute] = []
        let report = try await HappProxySettings.probeRelease(id: 9265, enabled: true) { route in
            calls.append(route)
            return release
        }
        #expect(calls == [.system])
        #expect(report.contains("маршрут: системный"))
        #expect(report.contains("серий: 0"))
    }

    @Test func happFailurePreservesBothRouteCodes() async throws {
        do {
            let _: (Int, AniRequestRoute) = try await HappMetadataFallback.load(enabled: true) { route in
                if route == .system { throw NSError(domain: "AniLiberty.HTTP", code: 404) }
                throw URLError(.cannotConnectToHost)
            }
            Issue.record("Expected failure on both routes")
        } catch {
            let failure = error as NSError
            #expect(failure.domain == "Happ.MetadataUnavailable")
            #expect(failure.code == URLError.cannotConnectToHost.rawValue)
            #expect(failure.userInfo["HappDirectFailure"] as? String == "AniLiberty.HTTP (404)")
        }
    }

    @Test func catalogueProxyAllowsReadOnlyKnownProviderEndpoints() throws {
        for address in [
            "https://api.yani.tv/anime?q=test",
            "https://api.yani.tv/anime/42",
            "https://api.yani.tv/anime/42/videos",
            "https://animego.org/search/anime?q=test",
            "https://animego.me/search/anime?q=test",
            "https://animego.me/player/42",
            "https://animego.org/player/42",
            "https://aniboom.one/embed/42",
            "https://plapi.cdnvideohub.com/api/v1/player/sv/playlist",
            "https://plapi.cdnvideohub.com/api/v1/player/sv/video/42"
        ] {
            #expect(CatalogNetwork.allowsProxy(URLRequest(url: try #require(URL(string: address)))))
        }
        for address in ["https://api.yani.tv/profile", "https://api.yani.tv/anime/42/list",
                        "https://example.test/anime", "http://api.yani.tv/anime"] {
            #expect(!CatalogNetwork.allowsProxy(URLRequest(url: try #require(URL(string: address)))))
        }
        var request = URLRequest(url: try #require(URL(string: "https://api.yani.tv/anime")))
        request.httpMethod = "POST"
        #expect(!CatalogNetwork.allowsProxy(request))
        request.httpMethod = "GET"
        request.setValue("Bearer synthetic", forHTTPHeaderField: "Authorization")
        #expect(!CatalogNetwork.allowsProxy(request))
    }

    @Test func catalogueProxyRetriesTransportFailuresNotExplicitDenials() {
        #expect(HappMetadataFallback.canRetry(NSError(domain: "CatalogNetwork.HTTP", code: 503)))
        #expect(HappMetadataFallback.canRetry(URLError(.timedOut)))
        for status in [401, 403, 429, 451] {
            let error = NSError(domain: "CatalogNetwork.HTTP", code: status)
            #expect(!HappMetadataFallback.canRetry(error))
            #expect(HappMetadataFallback.isExplicitDenial(error))
        }
        let region = NSError(domain: "CVH.RegionUnavailable", code: 5)
        #expect(HappMetadataFallback.isExplicitDenial(region))
        #expect(!HappMetadataFallback.canRetry(region))
    }

    @Test func standaloneXrayHasSeparateLoopbackPort() {
        #expect(HappProxySettings.localPort(socks: false, standalone: true) == 17809)
        #expect(HappProxySettings.localPort(socks: true, standalone: true) == 17809)
        #expect(HappProxySettings.localPort(socks: false, standalone: false) == 10809)
        #expect(HappProxySettings.localPort(socks: true, standalone: false) == 10808)
    }

    @Test func rejectsInvalidNativeStreamURL() throws {
        let json = #"{"id":"e","ordinal":1,"hls_480":"http://example.test/video.m3u8","hls_720":"https://example.test/video.m3u8"}"#
        let episode = try JSONDecoder().decode(Episode.self, from: Data(json.utf8))
        #expect(episode.catalogEpisode.options.map(\.label) == ["720p"])
    }
}
