import Foundation
import AVFoundation
import XCTest
@testable import Smotri

/// Opt-in network integration test, separate from deterministic regression tests.
/// Uses only the public provider API and normal AVPlayer playback, without access workarounds.
final class LiveAniLibertyTests: XCTestCase {
    @MainActor
    func testRegressionTitleNativeStartup() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_LIVE_CHECK"] == "1" else {
            throw XCTSkip("Live provider check is enabled only in the dedicated CI step.")
        }
        let query = "восхождение в тени"
        let results: [Release]
        do {
            results = try await AniAPI.searchReleases(query)
        } catch {
            XCTFail("Search failed: " + safeCode(error))
            return
        }
        let matches = results.filter { $0.year == 2022 && titleSearchScore(query: query, names: $0.searchNames) == 10000 }
        guard let release = matches.first, matches.count == 1, release.id == 9265 else {
            XCTFail("Expected one exact 2022 release; found \(matches.count)")
            return
        }
        print("SMOTRI_LIVE_METADATA: lowercase search exact title decoded; ID \(release.id)")
        // Reproduce entry from an external title with an incomplete provider
        // response, rather than exercising AVPlayer outside the app session.
        let external = try JSONDecoder().decode(YummyTitle.self, from: Data(
            #"{"anime_id":42,"anime_url":"kage-no-jitsuryokusha-ni-naritakute","title":"Восхождение в тени!","year":2022}"#.utf8))
        let provider = CatalogPlaybackProvider(
            loadEpisodes: { source in
                if case .yummy = source { throw URLError(.resourceUnavailable) }
                return try await CatalogPlaybackAPI.episodes(for: source)
            },
            searchAnimeGo: { _ in [] })
        let session = PlaybackSession(source: .yummy(external), provider: provider,
                                      history: WatchHistory(defaults: nil))
        session.player.isMuted = true
        defer { session.closePlayer() }
        await session.load()
        guard let episode = session.episodes.first(where: { $0.number == 1 }) else {
            XCTFail("Session did not discover first episode: " + provider.discoveryDiagnostics.joined(separator: "; "))
            return
        }
        guard episode.options.contains(where: { $0.providerID == .aniLiberty }) else {
            XCTFail("Session has no native variants: " + provider.discoveryDiagnostics.joined(separator: "; "))
            return
        }
        print("SMOTRI_LIVE_METADATA: external session discovered \(session.episodes.count) episodes")
        await session.open(episode)
        guard session.selectedOption?.providerID == .aniLiberty, session.error == nil,
              session.player.currentItem?.status == .readyToPlay else {
            XCTFail("Session native startup unavailable: " + (session.error ?? "unknown"))
            return
        }
        print("SMOTRI_LIVE_PLAYBACK: started \(session.selectedOption?.qualityLabel ?? "unknown") via PlaybackSession")
    }

    @MainActor
    func testSecondSeasonNativeStartup() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_LIVE_CHECK"] == "1" else {
            throw XCTSkip("Live provider check is enabled only in the dedicated CI step.")
        }
        let query = "Восхождение в тени! 2"
        let results = try await AniAPI.searchReleases(query)
        let candidates = results.filter { $0.year == 2023 && titleSearchScore(query: query, names: $0.searchNames) == 10000 }
        guard let release = candidates.first, candidates.count == 1 else {
            XCTFail("Second season: expected one exact 2023 release; found \(candidates.count)")
            return
        }
        print("SMOTRI_LIVE_METADATA: season 2 ID \(release.id); geo=\(String(describing: release.isBlockedByGeo)); copyright=\(String(describing: release.isBlockedByCopyrights))")
        let episodes: [CatalogEpisode]
        do {
            episodes = try await CatalogPlaybackAPI.nativeEpisodes(for: release)
        } catch {
            XCTFail("Second season detail failed: " + safeCode(error))
            return
        }
        guard let episode = episodes.first(where: { $0.number == 1 }) else {
            XCTFail("Second season first episode not decoded")
            return
        }
        let player = AVPlayer()
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        for option in orderedPlaybackOptions(episode.options) {
            guard case .direct(let url) = option.location else { continue }
            do {
                try await DirectPlaybackPreparation.start(url, player: player)
                print("SMOTRI_LIVE_PLAYBACK: started season 2 \(option.qualityLabel)")
                return
            } catch {
                print("Season 2 \(option.qualityLabel): " + safeCode(error))
            }
        }
        XCTFail("Second season native startup unavailable")
    }

    @MainActor
    func testKodikNativeStartup() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_KODIK_LIVE_CHECK"] == "1" else {
            throw XCTSkip("Kodik network check runs separately in GitHub Actions.")
        }
        let title = AnimeGoTitle(path: "/anime/boginya-kem-khochesh-pererodit-sya-v-drugom-mire-ya-rebrom-geroya-3360",
                                 title: "Богиня", english: nil, year: nil, posterURL: nil)
        let episode = CatalogEpisode(id: "animego:3360:episode:1", number: 1, options: [])
        let options: [PlaybackOption]
        do {
            options = try await CatalogPlaybackAPI.options(for: episode, source: .animeGo(title))
        } catch {
            XCTFail("Kodik catalogue request failed: " + safeCode(error))
            return
        }
        let player = AVPlayer()
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        for studio in ["AniDUB", "AniStar"] {
            guard let option = options.first(where: { $0.studio == studio && $0.engine == .kodik }) else {
                XCTFail("No native Kodik variant for " + studio)
                continue
            }
            do {
                guard case .direct(let url) = try await CatalogPlaybackAPI.resolve(option) else {
                    XCTFail("Resolver did not return media for " + studio)
                    continue
                }
                try await DirectPlaybackPreparation.start(url, player: player)
                XCTAssertEqual(player.currentItem?.status, .readyToPlay)
                print("SMOTRI_KODIK_LIVE: started " + studio)
            } catch {
                XCTFail(studio + ": " + safeCode(error))
            }
        }
    }

    @MainActor
    func testYummyKodikSeasonNativeStartup() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_YUMMY_KODIK_SEASON_CHECK"] == "1" else {
            throw XCTSkip("YummyAnime Kodik season playback is an opt-in network test.")
        }
        struct Response: Decodable { let response: [YummyVideo] }
        let videosURL = try XCTUnwrap(URL(string: "https://api.yani.tv/anime/8017/videos"))
        let pageURL = try XCTUnwrap(URL(string: "https://old.yummyani.me/catalog/item/odinochestvo-na-dvoih"))
        let (data, response) = try await URLSession.shared.data(from: videosURL)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let videos = try JSONDecoder().decode(Response.self, from: data).response
        let episode = try XCTUnwrap(yummyCatalogEpisodes(videos, pageURL: pageURL).first { $0.number == 1 })
        let option = try XCTUnwrap(episode.options.first { $0.engine == .kodik && $0.voiceKey == dubbingIdentity("SHIZA Project") })
        let player = AVPlayer()
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        do {
            let media = try await CatalogPlaybackProvider().resolveNativeMedia(option)
            XCTAssertFalse(media.streamsByQuality.isEmpty)
            print("SMOTRI_YUMMY_SEASON: native qualities " + media.streamsByQuality.keys.sorted().map(String.init).joined(separator: ","))
            try await DirectPlaybackPreparation.start(media.url, player: player)
            XCTAssertEqual(player.currentItem?.status, .readyToPlay)
        } catch {
            XCTFail("YummyAnime Kodik season startup: " + safeCode(error))
        }
    }

    @MainActor private func savedApplicationKey() throws -> String {
        let env = ProcessInfo.processInfo.environment
        var applicationKey = env["SMOTRI_YUMMY_APP_KEY"]
        if applicationKey == nil, env["SMOTRI_USE_SAVED_YUMMY"] == "1" {
            let local = AccountSecrets(defaults: UserDefaults(suiteName: "Smotri.Tests.ReadOnly")!,
                                       directory: AccountSecrets.accountDirectory)
            applicationKey = local.string("account.yummy.application-key.v2")
        }
        guard let key = applicationKey, !key.isEmpty else {
            throw XCTSkip("No YummyAnime application key configured for live CI.")
        }
        return key
    }

    @MainActor
    func testShadowAlternativeSeasons() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_SHADOW_ALTERNATIVE"] == "1" else {
            throw XCTSkip("Opt-in exact-season alternative playback probe.")
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = URL.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: folder) }
        let api = YummyAnime(secrets: AccountSecrets(defaults: defaults, directory: folder),
                             session: AccountRedirects.session)
        try api.saveKey(savedApplicationKey())
        let titles = try await api.search("Восхождение в тени")
        for (year, name) in [(2022, "Восхождение в тени!"), (2023, "Восхождение в тени! 2")] {
            let exact = titles.filter { $0.year == year && matchKey($0.title) == matchKey(name) }
            guard exact.count == 1, let title = exact.first else {
                print("SHADOW_QUESTION", titles.filter { $0.year == year }.map { ($0.id, $0.title) })
                XCTFail("No unique exact season for \(year)")
                continue
            }
            print("SHADOW_ALTERNATIVE", year, title.id, title.alias)
            let episodes = yummyCatalogEpisodes(try await api.videos(animeID: title.id), pageURL: title.pageURL)
            let player = AVPlayer()
            player.isMuted = true
            defer { player.pause(); player.replaceCurrentItem(with: nil) }
            guard let first = episodes.first(where: { $0.number == 1 }) else {
                XCTFail("No episode 1 for \(year)")
                continue
            }
            var started = false
            for option in first.options.filter(\.isNative).prefix(8) {
                do {
                    let media = try await CatalogPlaybackProvider().resolveNativeMedia(option)
                    try await DirectPlaybackPreparation.start(media.url, player: player)
                    started = true
                    print("SHADOW_PLAYBACK", year, option.playerName, option.studio)
                    break
                } catch { print("SHADOW_UNAVAILABLE", year, option.playerName, safeCode(error)) }
            }
            XCTAssertTrue(started, "No available stream for \(year)")
        }
    }

    /// Uses an application key explicitly configured for CI. It is not stored
    /// in preferences or printed in logs. The catalogue must confirm the title.
    @MainActor
    func testYummyCVHNativeStartup() async throws {
        let key = try savedApplicationKey()
        struct Response<T: Decodable>: Decodable { let response: T }
        func request<T: Decodable>(_ url: URL, type: T.Type) async throws -> T {
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue(key, forHTTPHeaderField: "X-Application")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("ru", forHTTPHeaderField: "Lang")
            let (data, response) = try await AccountRedirects.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard (200..<300).contains(http.statusCode) else {
                throw NSError(domain: "YummyAnime.LiveHTTP", code: http.statusCode)
            }
            return try JSONDecoder().decode(Response<T>.self, from: data).response
        }
        let titleName = "Одиночество на двоих"
        var search = URLComponents(string: "https://api.yani.tv/anime")!
        search.queryItems = [.init(name: "q", value: titleName), .init(name: "limit", value: "30")]
        do {
            let titles = try await request(try XCTUnwrap(search.url), type: [YummyTitle].self)
            let matches = titles.filter { $0.title.caseInsensitiveCompare(titleName) == .orderedSame }
            guard matches.count == 1, let title = matches.first else {
                XCTFail("YummyAnime live test requires one exact title; found \(matches.count)")
                return
            }
            let url = try XCTUnwrap(URL(string: "https://api.yani.tv/anime/\(title.id)/videos"))
            let videos = try await request(url, type: [YummyVideo].self)
            let episodes = yummyCatalogEpisodes(videos, pageURL: title.pageURL)
            let episode = try XCTUnwrap(episodes.first { $0.number == 1 })
            let player = AVPlayer()
            player.isMuted = true
            defer { player.pause(); player.replaceCurrentItem(with: nil) }
            for studio in ["SHIZA Project", "Animedia", "Persona99", "Get Smart Group"] {
                let candidates = episode.options.filter {
                    $0.voiceKey == dubbingIdentity(studio) && $0.isNative
                }
                var started = false
                var failures: [String] = []
                for option in candidates {
                    do {
                        guard case .direct(let url) = try await CatalogPlaybackAPI.resolve(option) else {
                            throw URLError(.unsupportedURL)
                        }
                        try await DirectPlaybackPreparation.start(url, player: player)
                        started = true
                        print("SMOTRI_CVH_LIVE: started " + studio)
                        break
                    } catch {
                        failures.append(safeCode(error))
                    }
                }
                if !started {
                    XCTFail(studio + ": " + (failures.isEmpty ? "no native option" : failures.joined(separator: "; ")))
                }
            }
        } catch {
            XCTFail("YummyAnime live catalogue: " + safeCode(error))
        }
    }

    /// Keep discovery stages independent, so a failed search does not hide the
    /// status of the known control title. No mirror or access bypass is used.
    @MainActor
    func testAnimeGoDiscoveryStages() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_ANIMEGO_DISCOVERY_CHECK"] == "1" else {
            throw XCTSkip("AnimeGo discovery runs in its own CI step.")
        }
        let query = "Монолог фармацевта 3"
        let season3 = AnimeGoTitle(path: "/anime/monolog-farmatsevta-3-3803",
                                   title: query, english: nil, year: nil, posterURL: nil)
        func report(_ stage: String, _ operation: () async throws -> String) async {
            let start = Date()
            do {
                let info = try await operation()
                print("SMOTRI_ANIMEGO_STAGE | \(stage) | PASS | \(Int(Date().timeIntervalSince(start) * 1000)) ms | \(info)")
            } catch {
                let code = safeCode(error)
                print("SMOTRI_ANIMEGO_STAGE | \(stage) | FAIL | \(Int(Date().timeIntervalSince(start) * 1000)) ms | \(code)")
                XCTFail(stage + ": " + code)
            }
        }
        await report("login_form_without_credentials") {
            try await AnimeGoAccount.probeLoginForm()
            return "public form and CSRF field available; no credentials submitted"
        }
        await report("season3_search") {
            let titles = try await AnimeGoSearch.search(query)
            let matches = titles.filter { $0.path == season3.path }
            guard matches.count == 1 else {
                throw NSError(domain: "AnimeGo.ExactTitleCount", code: matches.count)
            }
            return "exact title ID 3803 found"
        }
        let control = AnimeGoTitle(path: "/anime/boginya-kem-khochesh-pererodit-sya-v-drugom-mire-ya-rebrom-geroya-3360",
                                   title: "Богиня", english: nil, year: nil, posterURL: nil)
        let tabakoshka = AnimeGoTitle(path: "/anime/tabakoshka-3442",
                                      title: "Табакошка", english: nil, year: nil, posterURL: nil)
        await report("tabakoshka_search") {
            let titles = try await AnimeGoSearch.search(tabakoshka.title)
            guard titles.contains(where: { $0.path == tabakoshka.path }) else {
                throw NSError(domain: "AnimeGo.ExactTitleCount", code: 0)
            }
            return "exact title ID 3442 found"
        }
        for (prefix, title) in [("tabakoshka", tabakoshka), ("season3", season3), ("control", control)] {
            await report(prefix + "_direct_title") {
                guard let url = title.pageURL else { throw URLError(.badURL) }
                let actual = try await AnimeGoSearch.title(at: url)
                guard actual.path == title.path else { throw URLError(.cannotParseResponse) }
                return "title page decoded"
            }
            await report(prefix + "_page") {
                guard let text = try await AnimeGoSearch.description(for: title), !text.isEmpty else {
                    throw NSError(domain: "AnimeGo.DescriptionMissing", code: 1)
                }
                return "description decoded"
            }
            await report(prefix + "_episodes") {
                let episodes = try await CatalogPlaybackAPI.episodes(for: .animeGo(title))
                guard episodes.contains(where: { $0.number == 1 }) else {
                    throw NSError(domain: "AnimeGo.EpisodeOneMissing", code: 1)
                }
                return "\(episodes.count) episodes"
            }
            await report(prefix + "_voices") {
                let episode = CatalogEpisode(id: "live:episode:1", number: 1, options: [])
                let options = try await CatalogPlaybackAPI.options(for: episode, source: .animeGo(title))
                guard !options.isEmpty else { throw NSError(domain: "AnimeGo.VoicesMissing", code: 1) }
                let counts = Dictionary(grouping: options, by: \.playerName).map { player, variants in
                    "\(player): \(variants.count) total / \(variants.filter(\.isNative).count) native"
                }.sorted().joined(separator: "; ")
                return "\(options.count) advertised; \(options.filter(\.isNative).count) native candidates (not playback proof); " + counts
            }
        }
    }

    /// Acceptance criterion for the actual reported season, not another title.
    /// Use the provider's advertised native streams, without mirrors or web playback.
    @MainActor
    func testAnimeGoSeasonThreeNativeStartup() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_ANIMEGO_SEASON3_CHECK"] == "1" else {
            throw XCTSkip("Season three playback runs in its own CI step.")
        }
        let title = AnimeGoTitle(path: "/anime/monolog-farmatsevta-3-3803",
                                 title: "Монолог фармацевта 3", english: nil, year: nil, posterURL: nil)
        let episode = CatalogEpisode(id: "animego:3803:episode:1", number: 1, options: [])
        let options: [PlaybackOption]
        do {
            options = try await CatalogPlaybackAPI.options(for: episode, source: .animeGo(title))
            print("SMOTRI_SEASON3 | catalogue | PASS | \(options.count) variants")
        } catch {
            print("SMOTRI_SEASON3 | catalogue | FAIL | " + safeCode(error))
            print("SMOTRI_SEASON3 | playback | NOT_RUN | catalogue unavailable")
            XCTFail("Season three catalogue: " + safeCode(error))
            return
        }
        // Only direct media or already supported AniBoom media. A web-only
        // reference or an unverified protected-player adapter is not proof of playback.
        let candidates = orderedPlaybackOptions(options).filter {
            $0.providerID == .animeGo && ($0.engine == .directMedia || $0.engine == .aniBoom)
        }
        guard !candidates.isEmpty else {
            print("SMOTRI_SEASON3 | playback | NOT_RUN | no supported native media")
            XCTFail("No supported native stream advertised by AnimeGo for season three")
            return
        }
        let player = AVPlayer()
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        for option in candidates.prefix(6) {
            do {
                guard case .direct(let url) = try await CatalogPlaybackAPI.resolve(option) else {
                    throw URLError(.unsupportedURL)
                }
                print("SMOTRI_SEASON3 | resolve | PASS | \(option.studio) / \(option.playerName)")
                do {
                    try await DirectPlaybackPreparation.start(url, player: player)
                    XCTAssertEqual(player.currentItem?.status, .readyToPlay)
                    print("SMOTRI_SEASON3 | playback | PASS | \(option.studio) / \(option.playerName)")
                    return
                } catch {
                    print("SMOTRI_SEASON3 | playback | FAIL | \(option.studio) / " + safeCode(error))
                }
            } catch {
                print("SMOTRI_SEASON3 | resolve | FAIL | \(option.studio) / " + safeCode(error))
                if CatalogNetwork.isExplicitDenial(error) { break }
            }
        }
        XCTFail("Season three native playback did not start")
    }

    private func safeCode(_ error: Error) -> String {
        switch error {
        case DecodingError.typeMismatch(_, let context),
             DecodingError.valueNotFound(_, let context),
             DecodingError.keyNotFound(_, let context),
             DecodingError.dataCorrupted(let context):
            return "DecodingError at " + context.codingPath.map(\.stringValue).joined(separator: ".")
        default:
            let value = error as NSError
            return "\(value.domain) (\(value.code))"
        }
    }
}

extension LiveAniLibertyTests {
    @MainActor
    func testRecommendationFirstSeasons() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_FIRST_SEASONS"] == "1" else {
            throw XCTSkip("Opt-in public recommendation shelves.")
        }
        let catalog = RecommendationCatalog()
        let series = try await RecommendationSeries.fetch()
        XCTAssertNotNil(series.family(of: "Дни Сакамото"))
        for genres in [[], ["Экшен", "Комедия", "Романтика"]] {
            var previous: [SearchSuggestion] = []
            for page in 1...2 {
                let batch = await catalog.load(names: genres, page: page, providers: [.aniLiberty, .animeGo])
                XCTAssertEqual(batch.failed, [])
                let new = RecommendationCatalog.distinct(batch.titles, after: previous, excluding: nil, series: series)
                print("SMOTRI_FIRST_SEASONS", page, batch.titles.count, new.count, new.map { $0.metadata.title })
                XCTAssertFalse(new.isEmpty)
                XCTAssertTrue(RecommendationCatalog.distinct(new, after: previous + new, excluding: nil, series: series).isEmpty)
                previous += new
            }
        }
    }

    @MainActor
    func testRecommendationPagesAndNewReleases() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_RECOMMENDATIONS"] == "1" else {
            throw XCTSkip("Opt-in three-provider catalog probe.")
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = URL.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: folder) }
        let api = YummyAnime(secrets: AccountSecrets(defaults: defaults, directory: folder),
                             session: AccountRedirects.session)
        try api.saveKey(savedApplicationKey())
        let providers: [PlaybackProviderID] = [.aniLiberty, .animeGo, .yummy]
        let catalog = RecommendationCatalog()
        for genres in [[], ["Фэнтези"]] {
            var previous: [SearchSuggestion] = []
            for page in 1...2 {
                let batch = await catalog.load(names: genres, page: page, providers: providers) { key in
                    try await RecommendationCatalog.fetch(key, yummy: api)
                }
                let new = RecommendationCatalog.distinct(batch.titles, after: previous, excluding: nil)
                let counts = providers.map { provider in new.filter { $0.provider == provider }.count }
                print("SMOTRI_RECOMMENDATIONS", genres, page, counts, batch.failed, batch.remaining)
                XCTAssertEqual(batch.failed, [])
                XCTAssertTrue(counts.allSatisfy { $0 > 0 })
                if page == 1 { XCTAssertEqual(batch.remaining, providers) }
                if let title = new.first(where: { $0.provider == .animeGo }) {
                    XCTAssertNotNil(title.year)
                    XCTAssertFalse(title.genres.isEmpty)
                }
                previous.append(contentsOf: new)
            }
        }
        let goUpdates = try await AnimeGoSearch.updates()
        let yummyUpdates = try await api.updates()
        print("SMOTRI_RELEASES", goUpdates.count, yummyUpdates.count)
        XCTAssertFalse(goUpdates.isEmpty)
        XCTAssertFalse(yummyUpdates.isEmpty)
        let goAnnouncements = try await AnimeGoSearch.catalog(page: 1, announcements: true)
        let yummyAnnouncements = try await api.catalog(page: 1, announcements: true)
        print("SMOTRI_ANNOUNCEMENTS", goAnnouncements.count, yummyAnnouncements.count)
        XCTAssertFalse(goAnnouncements.isEmpty)
        XCTAssertFalse(yummyAnnouncements.isEmpty)
        XCTAssertTrue(yummyAnnouncements.allSatisfy { $0.animeStatus?.alias == "announcement" })
    }
}

extension LiveAniLibertyTests {
    @MainActor
    func testSplitSeasonPlayback() async throws {
        guard ProcessInfo.processInfo.environment["SMOTRI_SPLIT_SEASONS"] == "1" else {
            throw XCTSkip("Opt-in playback check for split TV seasons.")
        }
        let player = AVPlayer()
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        for (start, end, expectedLast) in [(9886, 9969, 11), (9670, 10164, 27), (10164, 10318, 12)] {
            let from: Release = try await AniAPI.fetch("/anime/releases/\(start)", fresh: true)
            let links: [Franchise] = try await AniAPI.fetch("/anime/franchises/release/\(start)", fresh: true)
            let matches = SeasonContinuation.numbered(after: from, franchises: links).filter(\.automatic)
            XCTAssertEqual(matches.count, 1)
            let choice = try XCTUnwrap(matches.first)
            XCTAssertEqual(choice.source.metadata.providerID, String(end))
            let final = try XCTUnwrap(from.episodes?.max(by: { $0.ordinal < $1.ordinal }))
            XCTAssertEqual(final.ordinal, Double(expectedLast))
            let upcoming = try await CatalogPlaybackAPI.episodes(for: choice.source)
            let first = try XCTUnwrap(choice.firstEpisode(in: upcoming, after: CatalogTitleMetadata(from), finalNumber: final.ordinal))
            XCTAssertEqual(first.number, 1)
            for item in [final.catalogEpisode, first] {
                let option = try XCTUnwrap(item.options.last)
                guard case .direct(let url) = option.location else { return XCTFail("No native stream") }
                do {
                    try await DirectPlaybackPreparation.start(url, player: player)
                    XCTAssertEqual(player.currentItem?.status, .readyToPlay)
                    player.pause()
                    player.replaceCurrentItem(with: nil)
                } catch {
                    XCTFail("Playback check \(start) → \(end) \(item.number): " + safeCode(error))
                }
            }
            print("SMOTRI_CONTINUATION", start, expectedLast, "→", end, Int(first.number))
        }
    }
}
