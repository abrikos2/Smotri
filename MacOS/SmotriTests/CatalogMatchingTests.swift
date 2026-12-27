import Foundation
import Testing
@testable import Smotri

@MainActor
struct CatalogMatchingTests {
    private func release(year: Int?, english: String?, shikimoriID: Int?) -> Release {
        Release(id: 1, shikimori: shikimoriID.map { Release.ExternalID(id: $0) },
                name: Release.Name(main: "Название", english: english), year: year,
                poster: nil, description: nil, episodes: nil)
    }

    @Test func animeGoEpisodeParserKeepsNumberAndIdentifierOnSameElement() {
        let html = """
        <button data-episode='105' title="Episode > one" data-episode-number='1'>1</button>
        <button data-episode-number="2" data-episode="106">2</button>
        <button data-episode-number="3">3</button><button data-episode="999">other</button>
        <button data-episode-number="4" data-episode="107">4</button>
        <button data-episode-number="4" data-episode="108">conflict</button>
        <!-- <button data-episode-number="5" data-episode="109">5</button> -->
        """
        #expect(AnimeGoAPI.parseEpisodeIDs(html) == [1: "105", 2: "106"])
    }

    @Test func animeGoVoiceParserHandlesQuotedGreaterThanAndApostrophe() throws {
        let html = """
        <button data-action="click->player#select" data-translation-title="Studio's Voice"
            data-player='https://aniboom.one/example' data-provider-title='AniBoom'>Watch</button>
        <!-- <button data-translation-title="Fake" data-player="https://aniboom.one/fake" data-provider-title="AniBoom"></button> -->
        """
        let voices = AnimeGoAPI.parseVoices(html)
        #expect(voices.count == 1)
        #expect(voices.first?.name == "Studio's Voice")
        #expect(voices.first?.embedURL.path == "/example")
    }

    @Test func directAnimeGoTitleUsesConfirmedPageAndRejectsWrongOrigin() async throws {
        let url = try #require(AnimeGoSearch.directTitleURL("https://animego.me/anime/monolog-farmatsevta-3-3803"))
        #expect(AnimeGoSearch.directTitleURL("https://animego.me.evil.test/anime/sample-42") == nil)
        #expect(AnimeGoSearch.directTitleURL("https://animego.me/anime/sample-42?token=example") == nil)
        #expect(AnimeGoSearch.directTitleURL("https://animego.me/search/anime") == nil)
        let title = try await AnimeGoSearch.title(at: url) { request in
            #expect(request.url == url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data("<h1 data-action='click->title#open'>Монолог фармацевта 3</h1>".utf8), response)
        }
        #expect(title.title == "Монолог фармацевта 3")
        #expect(title.path == url.path)
        #expect(title.year == nil)
    }

    @Test func directAnimeGoTitlePreservesServerRefusal() async throws {
        let url = try #require(AnimeGoSearch.directTitleURL("https://animego.me/anime/sample-42"))
        var requests = 0
        do {
            _ = try await AnimeGoSearch.title(at: url) { _ in
                requests += 1
                let response = try #require(HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil))
                return (Data(), response)
            }
            Issue.record("Expected explicit provider refusal")
        } catch {
            #expect((error as NSError).domain == "AnimeGo.CatalogPageHTTP")
            #expect((error as NSError).code == 403)
        }
        #expect(requests == 1)
    }

    @Test func animeGoHTTPDiagnosticsDoNotExposeCookiesOrResponseBody() throws {
        let url = try #require(URL(string: "https://animego.me/search/anime?q=private-query"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 500,
            httpVersion: nil, headerFields: [
                "Server": "ddos-guard",
                "Content-Type": "text/html; charset=UTF-8",
                "Set-Cookie": "session=private-cookie",
                "X-Secret": "private-header"
            ]))
        let error = CatalogNetwork.animeGoHTTPError("AnimeGo.SearchHTTP", response: response, data: Data("private-body".utf8))
        let report = CatalogNetwork.diagnosticCode(error)
        #expect(report.contains("AnimeGo.SearchHTTP (500)"))
        #expect(report.contains("DDoS-Guard"))
        #expect(report.contains("text/html"))
        #expect(report.contains("12 байт"))
        #expect(!report.contains("private-"))
    }

    @Test func animeGoVPNHintOnlyForRelevantNetworkFailures() {
        for status in [500, 502, 503, 504] {
            #expect(CatalogNetwork.animeGoNetworkHint(NSError(domain: "AnimeGo.LoginFormHTTP", code: status)) != nil)
            #expect(CatalogNetwork.animeGoNetworkHint(NSError(domain: "AnimeGo.SearchHTTP", code: status)) != nil)
        }
        for status in [401, 403, 404, 429, 451] {
            #expect(CatalogNetwork.animeGoNetworkHint(NSError(domain: "AnimeGo.SearchHTTP", code: status)) == nil)
        }
        #expect(CatalogNetwork.animeGoNetworkHint(NSError(domain: "AnimeGo.LoginNotConfirmed", code: 1)) == nil)
        #expect(CatalogNetwork.animeGoNetworkHint(NSError(domain: "AniLiberty.HTTP", code: 500)) == nil)
        #expect(CatalogNetwork.animeGoNetworkHint(URLError(.timedOut)) != nil)
    }

    @Test func animeGoSessionRestoresLocallyAndStaysSignedOutAfterLogout() throws {
        let suite = "Smotri.AnimeGo.Session.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let expires = Date().addingTimeInterval(3600)
        let cookie = try #require(HTTPCookie(properties: [
            .name: "REMEMBERME", .value: "test-session", .domain: ".animego.me",
            .path: "/", .expires: expires, .secure: "TRUE"
        ]))
        let folder = URL.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AnimeGoSessionStore(secrets: AccountSecrets(defaults: defaults, directory: folder))
        #expect(store.save(cookie))

        let reopened = AnimeGoSessionStore(secrets: AccountSecrets(defaults: try #require(UserDefaults(suiteName: suite)), directory: folder))
        let restored = reopened.restore()
        #expect(restored?.value == "test-session")
        #expect(restored?.isSecure == true)

        reopened.clear()
        #expect(reopened.restore() == nil)
        #expect(store.restore() == nil)
    }

    @Test func animeGoMigratesOnlyValidUnexpiredLegacySession() throws {
        struct LegacyCookie: Encodable {
            let value: String
            let expires: Date
        }
        let suite = "Smotri.AnimeGo.LegacySession.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = URL.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AnimeGoSessionStore(secrets: AccountSecrets(defaults: defaults, directory: folder))
        let expired = try JSONEncoder().encode(LegacyCookie(value: "expired", expires: Date().addingTimeInterval(-3600)))
        defaults.set(expired, forKey: "account.animego.session.v2")
        #expect(store.restore() == nil)
        #expect(store.sessionID == nil)

        let valid = try JSONEncoder().encode(LegacyCookie(value: "migrated", expires: Date().addingTimeInterval(3600)))
        defaults.set(valid, forKey: "account.animego.session.v2")
        #expect(store.restore()?.value == "migrated")
        let session = store.sessionID
        #expect(store.restore()?.value == "migrated")
        #expect(session != nil && session == store.sessionID)

        let unrelated = try #require(HTTPCookie(properties: [
            .name: "REMEMBERME", .value: "foreign-session", .domain: "example.test",
            .path: "/", .expires: Date().addingTimeInterval(3600)
        ]))
        #expect(!store.save(unrelated))
        #expect(store.restore()?.value == "migrated")
    }

    @Test func animeGoLoginFormUsesOnlyValidatedSameOriginEndpoint() throws {
        let html = """
        <form action="/login" method="POST">
            <input name="_username" type="text">
            <input name="_password" type="password">
            <input value="test-csrf" type="hidden" name="_csrf_token">
            <input name="_remember_me" type="checkbox">
        </form>
        """
        let form = try AnimeGoLoginForm.parse(html)
        let request = form.request(username: "test+mail@example.test", password: "p&=+ test")
        #expect(request.url?.absoluteString == "https://animego.me/login")
        #expect(request.httpMethod == "POST")
        let body = try #require(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        #expect(body.contains("_username=test%2Bmail%40example.test"))
        #expect(body.contains("_password=p%26%3D%2B%20test"))
        #expect(body.contains("_csrf_token=test-csrf"))
        #expect(body.contains("_remember_me=on"))
        for action in ["https://example.test/login", "https://animego.me.evil.test/login", "http://animego.me/login", "/unrelated"] {
            let modified = html.replacingOccurrences(of: "action=\"/login\"", with: "action=\"\(action)\"")
            #expect(throws: (any Error).self) { try AnimeGoLoginForm.parse(modified) }
        }
        #expect(throws: (any Error).self) { try AnimeGoLoginForm.parse("<html><title>Access denied</title></html>") }
        #expect(throws: (any Error).self) {
            try AnimeGoLoginForm.parse(html.replacingOccurrences(of: "name=\"_csrf_token\"", with: "name=\"other\""))
        }
    }

    @Test func animeGoSearchPreservesStatusAndDoesNotRetryDenial() async throws {
        for status in [403, 429, 451, 500, 503] {
            var requests = 0
            do {
                _ = try await AnimeGoSearch.search("Монолог фармацевта 3", fetch: { request in
                    requests += 1
                    let url = try #require(request.url)
                    let response = try #require(HTTPURLResponse(url: url, statusCode: status,
                                                                httpVersion: nil, headerFields: nil))
                    return (Data(), response)
                })
                Issue.record("Expected HTTP failure")
            } catch {
                #expect((error as NSError).domain == "AnimeGo.SearchHTTP")
                #expect((error as NSError).code == status)
                #expect(CatalogNetwork.isExplicitDenial(error) == [403, 429, 451].contains(status))
            }
            #expect(requests == 1)
        }
    }

    @Test func animeGoSearchDoesNotTreatChallengeAsEmptyResults() async throws {
        do {
            _ = try await AnimeGoSearch.search("Монолог фармацевта 3", fetch: { request in
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(url: url, statusCode: 200,
                                                            httpVersion: nil, headerFields: nil))
                return (Data("<html><title>Just a moment...</title></html>".utf8), response)
            })
            Issue.record("Expected challenge response error")
        } catch {
            #expect((error as NSError).domain == "AnimeGo.SearchAccessChallenge")
            #expect(CatalogNetwork.isExplicitDenial(error))
        }
    }

    @Test func animeGoRefreshesRealCatalogPageOnceAfterServerError() async throws {
        let page = try #require(URL(string: "https://animego.me/anime/sample-42"))
        var requests: [URLRequest] = []
        let html = try await AnimeGoAPI.playerHTML("/player/42", catalogPage: page, fetch: { request in
            requests.append(request)
            let status = requests.count == 1 ? 500 : 200
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: status,
                                                        httpVersion: nil, headerFields: nil))
            return (Data(#"{"status":"success","data":{"content":"ok"}}"#.utf8), response)
        })
        #expect(html == "ok")
        #expect(requests.compactMap { $0.url?.path } == ["/player/42", "/anime/sample-42", "/player/42"])
        #expect(requests.first?.value(forHTTPHeaderField: "Referer") == page.absoluteString)
        #expect(requests.last?.value(forHTTPHeaderField: "X-Requested-With") == "XMLHttpRequest")
    }

    @Test func cvhAcceptsOnlyProviderIssuedMediaAndSuccessfulStatus() throws {
        let json = #"{"status":"STATUS_OK","sources":{"mpegHighUrl":"https://media.okcdn.ru/720.mp4","mpegFullHdUrl":"https://media.vkuser.net/1080.mp4"}}"#
        let video = try JSONDecoder().decode(CVHPlaybackAPI.Video.self, from: Data(json.utf8))
        let media = try CVHPlaybackAPI.nativeMedia(in: video)
        #expect(media.url.path == "/1080.mp4")
        #expect(media.alternateVideoURLs.map(\.path) == ["/1080.mp4", "/720.mp4"])
        let hls = #"{"status":"STATUS_OK","sources":{"hlsUrl":"https://media.okcdn.ru/master.m3u8","mpegHighUrl":"https://media.okcdn.ru/720.mp4"}}"#
        #expect(try CVHPlaybackAPI.mediaURL(in: JSONDecoder().decode(CVHPlaybackAPI.Video.self, from: Data(hls.utf8))).path == "/master.m3u8")
        for raw in [
            #"{"status":"STATUS_BLOCKED","sources":{"mpegHighUrl":"https://media.okcdn.ru/720.mp4"}}"#,
            #"{"status":"STATUS_OK","sources":{"mpegHighUrl":"https://okcdn.ru.evil.example/720.mp4"}}"#,
            #"{"status":"STATUS_OK","sources":{}}"#
        ] {
            let video = try JSONDecoder().decode(CVHPlaybackAPI.Video.self, from: Data(raw.utf8))
            #expect(throws: (any Error).self) { try CVHPlaybackAPI.mediaURL(in: video) }
        }
    }

    @Test func optionalCVHDiscoveryHasShortTimeoutAndNoRetry() async throws {
        let session = CVHPlaybackAPI.freshSession(discoveryOnly: true)
        defer { session.invalidateAndCancel() }
        #expect(session.configuration.timeoutIntervalForRequest == 6)
        #expect(session.configuration.timeoutIntervalForResource == 8)
        let request = URLRequest(url: try #require(URL(string: "https://example.test/playlist")))
        var attempts = 0
        do {
            _ = try await CVHPlaybackAPI.getResponse(request, retryTransient: false) { _ in
                attempts += 1
                throw URLError(.timedOut)
            }
            Issue.record("Expected timeout")
        } catch {
            #expect((error as NSError).domain == "CVH.Playlist.Timeout")
        }
        #expect(attempts == 1)
    }

    @Test func cvhRetriesTimeoutOnceButNeverRetriesProviderDenial() async throws {
        let url = try #require(URL(string: "https://example.test/playlist"))
        let request = URLRequest(url: url)
        var attempts = 0
        let result = try await CVHPlaybackAPI.getResponse(request) { _ in
            attempts += 1
            if attempts == 1 { throw URLError(.timedOut) }
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data("ok".utf8), response)
        }
        #expect(attempts == 2)
        #expect(result == Data("ok".utf8))
        for status in [401, 403, 429, 451] {
            attempts = 0
            do {
                _ = try await CVHPlaybackAPI.getResponse(request) { _ in
                    attempts += 1
                    let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                    return (Data(), response)
                }
                Issue.record("Expected provider refusal")
            } catch {
                #expect((error as NSError).code == status)
            }
            #expect(attempts == 1)
        }
        attempts = 0
        do {
            _ = try await CVHPlaybackAPI.getResponse(request) { _ in
                attempts += 1
                throw URLError(.timedOut)
            }
            Issue.record("Expected bounded timeout")
        } catch {
            #expect((error as NSError).domain == "CVH.Playlist.Timeout")
        }
        #expect(attempts == 2)
    }

    @Test func animeGoNeverRetriesExplicitDenial() async throws {
        let page = try #require(URL(string: "https://animego.me/anime/sample-42"))
        for status in [401, 403, 429, 451] {
            var count = 0
            do {
                _ = try await AnimeGoAPI.playerHTML("/player/42", catalogPage: page, fetch: { request in
                    count += 1
                    let url = try #require(request.url)
                    let response = try #require(HTTPURLResponse(url: url, statusCode: status,
                                                                httpVersion: nil, headerFields: nil))
                    return (Data(), response)
                })
                Issue.record("Expected explicit provider denial")
            } catch {
                #expect((error as NSError).code == status)
                #expect(CatalogNetwork.isExplicitDenial(error))
            }
            #expect(count == 1)
        }
    }

    @Test func animeGoParserHandlesAttributeOrderAndNestedYear() throws {
        let html = """
        <article class='g-col-6 ani-grid__item'>
          <a href='/anime/sample-1'><img src='https://example.test/a.jpg'></a>
          <a href='/anime/sample-1' class='title' title='Sample &amp; Story'>Sample</a>
          <div style='--lines-to-show:1'>Sample Original</div>
          <a class='ani-grid__item-genres__link extra'><span>2010</span></a>
        </article>
        <div class="ani-grid__item g-col-6">
          <a title="Another Story" href="/anime/sample-2">Another</a>
          <span class="ani-grid__item-genres__link">2024</span>
        </div>
        """
        let results = AnimeGoSearch.parseResults(html)
        #expect(results.count == 2)
        let first = try #require(results.first)
        #expect(first.title == "Sample & Story")
        #expect(first.english == "Sample Original")
        #expect(first.year == 2010)
        #expect(results.last?.year == 2024)
    }

    @Test func animeGoParserPrefersVisibleTitleAndOriginalNameClass() throws {
        let html = """
        <div class="ani-grid__item g-col-6">
          <a href="/anime/sample-42" title="Poster tooltip">Poster</a>
          <div class="ani-grid__item-title"><a href="/anime/sample-42">Visible <b>Title</b></a></div>
          <div class="fw-lighter text-muted">Original Name</div>
          <span class="ani-grid__item-genres__link">2010</span>
        </div>
        """
        let item = try #require(AnimeGoSearch.parseResults(html).first)
        #expect(item.title == "Visible Title")
        #expect(item.english == "Original Name")
        #expect(item.year == 2010)
    }

    @Test func animeGoKeepsAllAdvertisedVoicesButOnlyResolvesSupportedProviders() throws {
        let html = """
        <button data-provider-title='AniBoom' data-player='https://aniboom.one/example' data-translation-title='Studio A'></button>
        <button data-translation-title="AniDUB" data-player="https://embed.example.test/1" data-provider-title="Other Player"></button>
        <button data-translation-title="AniDUB" data-player="https://embed.example.test/1" data-provider-title="Other Player"></button>
        <button data-provider-title="AniBoom" data-player="https://unknown.example.test/1" data-translation-title="Studio B"></button>
        """
        let voices = AnimeGoAPI.parseVoices(html)
        #expect(voices.count == 3)
        #expect(voices.contains { $0.name == "AniDUB" })
        #expect(voices.filter(\.supportsNative).count == 1)
        let options = CatalogPlaybackAPI.nativeOptions(for: voices, animeID: "42", episode: 1)
        #expect(options.count == 1)
        #expect(options.first?.label == "Studio A")
        let page = try #require(URL(string: "https://animego.me/anime/sample-42"))
        let unified = CatalogPlaybackAPI.unifiedOptions(for: voices, animeID: "42", episode: 1, pageURL: page)
        #expect(unified.count == 3)
        let dub = try #require(unified.first { $0.studio == "AniDUB" })
        #expect(dub.webReference?.canOpen == true)
        #expect(dub.webReference?.episode == 1)
        #expect(dub.playerName == "Other Player")
        #expect(!dub.isNative)
        let candidates = playbackCandidates(preferred: options[0], options: unified, failedIDs: [], allowOtherVoices: true)
        #expect(candidates.filter { !$0.isNative }.isEmpty)
    }

    @Test func animeGoParserDoesNotInventMissingYearOrUseNextCardYear() {
        let html = """
        <div class="ani-grid__item g-col-6">
          <a title="Sample" href="/anime/sample-2010">Sample</a>
        </div>
        <div class="ani-grid__item g-col-6">
          <a href="/anime/another" title="Another">Another</a>
          <span class="ani-grid__item-genres__link">2025</span>
        </div>
        """
        let results = AnimeGoSearch.parseResults(html)
        #expect(results.count == 2)
        #expect(results.first?.year == nil)
        #expect(results.last?.year == 2025)
    }

    @Test func matchesAnimeGoOnlyWhenNameAndYearAgree() {
        let title = AnimeGoTitle(path: "/anime/test-1", title: "Тайтл",
                                 english: "Fullmetal Alchemist: Brotherhood", year: 2009, posterURL: nil)
        #expect(matches(release(year: 2009, english: "Fullmetal Alchemist Brotherhood", shikimoriID: nil), title))
        #expect(!matches(release(year: 2003, english: "Fullmetal Alchemist Brotherhood", shikimoriID: nil), title))
        #expect(!matches(release(year: nil, english: "Fullmetal Alchemist Brotherhood", shikimoriID: nil), title))
    }

    @Test func matchesExactRussianTitleWhenEnglishDiffers() {
        let title = AnimeGoTitle(path: "/anime/test-1", title: "Название",
                                 english: "Different transliteration", year: 2022, posterURL: nil)
        #expect(matches(release(year: 2022, english: "Other transliteration", shikimoriID: nil), title))
        #expect(!matches(release(year: 2023, english: "Other transliteration", shikimoriID: nil), title))
    }

    @Test func detailAddsAlternateNamesWithoutDependingOnURLFormat() throws {
        let short = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":42,"anime_url":"sample","title":"Русский перевод"}"#.utf8))
        let response = try JSONDecoder().decode(YummyDetailResponse.self, from: Data(#"{"response":{"anime_id":42,"title":"Русский перевод","original_title":"Sample Original","other_titles":["English Title","Другой перевод"],"japanese":"サンプル","year":2010,"remote_ids":{"shikimori_id":123},"anime_url":"https://example.test/catalog/item/sample"}}"#.utf8))
        let enriched = try short.enriched(with: response.response)
        #expect(enriched.alias == short.alias)
        #expect(enriched.year == 2010)
        #expect(enriched.remoteIDs?.shikimoriID == 123)
        #expect(catalogLookupNames(enriched.catalogTitleNames) == ["Русский перевод", "Sample Original", "English Title", "Другой перевод"])
        let other = AnimeGoTitle(path: "/anime/sample", title: "Другой перевод", english: "Sample Original", year: 2010, posterURL: nil)
        #expect(matchesExternalTitles(other, enriched))
        #expect(!matchesExternalTitles(other, short))
    }

    @Test func detailRejectsConflictingIdentity() throws {
        let short = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":42,"anime_url":"sample","title":"Sample","year":2010,"remote_ids":{"shikimori_id":123}}"#.utf8))
        for raw in [#"{"anime_id":43,"year":2010}"#, #"{"anime_id":42,"year":2011}"#, #"{"anime_id":42,"remote_ids":{"shikimori_id":124}}"#] {
            let detail = try JSONDecoder().decode(YummyTitleDetail.self, from: Data(raw.utf8))
            #expect(throws: (any Error).self) { try short.enriched(with: detail) }
        }
    }

    @Test func externalMatchRequiresSameTitleAndYear() throws {
        let yummy = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":42,"anime_url":"sample","title":"Восхождение в тени!","year":2022}"#.utf8))
        let exact = AnimeGoTitle(path: "/anime/test-1", title: "Восхождение в тени", english: nil, year: 2022, posterURL: nil)
        let sequel = AnimeGoTitle(path: "/anime/test-2", title: "Восхождение в тени 2", english: nil, year: 2023, posterURL: nil)
        #expect(matchesExternalTitles(exact, yummy))
        #expect(!matchesExternalTitles(sequel, yummy))
        #expect(uniqueMatch([exact, exact], where: { matchesExternalTitles($0, yummy) }) == nil)
    }

    @Test func externalMatchUsesOriginalAndAlternateNamesWithoutAniLiberty() throws {
        let yummy = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":42,"anime_url":"sample","title":"Русский перевод A","original_title":"Sample Original","other_titles":["Русский перевод B"],"year":2010}"#.utf8))
        let exact = AnimeGoTitle(path: "/anime/test-1", title: "Русский перевод B", english: "Sample Original", year: 2010, posterURL: nil)
        let sequel = AnimeGoTitle(path: "/anime/test-2", title: "Русский перевод B", english: "Sample Original", year: 2011, posterURL: nil)
        let unknownYear = AnimeGoTitle(path: "/anime/test-3", title: "Русский перевод B", english: "Sample Original", year: nil, posterURL: nil)
        #expect(matchesExternalTitles(exact, yummy))
        #expect(!matchesExternalTitles(sequel, yummy))
        #expect(!matchesExternalTitles(unknownYear, yummy))
        #expect(yummy.searchNames.contains("Sample Original"))
    }

    @Test func alternateCatalogLookupsContinueAfterErrorAndDeduplicateIDs() async throws {
        let item = AnimeGoTitle(path: "/anime/test-1", title: "Другой перевод", english: "Original", year: 2010, posterURL: nil)
        var queries: [String] = []
        var errors = 0
        let results = try await discoverCatalogCandidates(names: ["Первое название", "Original", "Другой перевод", "original"], search: { name in
            queries.append(name)
            if name == "Первое название" { throw URLError(.timedOut) }
            return [item]
        }, onError: { _ in errors += 1 })
        #expect(queries == ["Первое название", "Original", "Другой перевод"])
        #expect(results.map(\.id) == [item.id])
        #expect(errors == 1)
    }

    @Test func matchesYummyOnlyByKnownShikimoriID() throws {
        let data = Data(#"{"anime_id":42,"anime_url":"sample","title":"Тайтл","year":2024,"remote_ids":{"shikimori_id":123}}"#.utf8)
        let yummy = try JSONDecoder().decode(YummyTitle.self, from: data)
        #expect(matchesYummy(release(year: 2024, english: nil, shikimoriID: 123), yummy))
        #expect(!matchesYummy(release(year: 2024, english: nil, shikimoriID: 124), yummy))
        #expect(!matchesYummy(release(year: 2024, english: nil, shikimoriID: nil), yummy))
    }

    @Test func matchesYummyByExactTitleAndYearWhenIDIsMissing() throws {
        let json = #"{"anime_id":42,"anime_url":"sample","title":"Название","year":2024}"#
        let yummy = try JSONDecoder().decode(YummyTitle.self, from: Data(json.utf8))
        #expect(matchesYummy(release(year: 2024, english: nil, shikimoriID: nil), yummy))
        #expect(!matchesYummy(release(year: 2023, english: nil, shikimoriID: nil), yummy))
        #expect(!matchesYummy(release(year: nil, english: nil, shikimoriID: nil), yummy))
    }

    @Test(arguments: [(0, BookmarkCategory.watching), (1, .planned), (2, .watched), (3, .dropped), (5, .paused)])
    func mapsYummyCategories(id: Int, expected: BookmarkCategory) throws {
        let json = #"{"anime_id":42,"title":"Test","user":{"list":{"list":{"id":\#(id)}}}}"#
        let item = try JSONDecoder().decode(YummyListItem.self, from: Data(json.utf8))
        #expect(item.category == expected)
    }

    @Test func decodesEpisodeAndRejectsNonHTTPSPlayer() throws {
        let data = Data(#"{"video_id":9,"number":"12","iframe_url":"http://example.test/player","data":{"dubbing":"Voice"}}"#.utf8)
        let video = try JSONDecoder().decode(YummyVideo.self, from: data)
        #expect(video.episode == 12)
        #expect(video.url == nil)
        #expect(video.name == "Voice")
    }

    @Test func acceptsYummyProtocolRelativeLinks() throws {
        let video = try JSONDecoder().decode(YummyVideo.self, from: Data(#"{"video_id":1,"number":"1","iframe_url":"//alloha.yani.tv/?episode=1"}"#.utf8))
        #expect(video.url?.absoluteString == "https://alloha.yani.tv/?episode=1")
        #expect(video.playbackOption == nil)
        let title = try JSONDecoder().decode(YummyTitle.self, from: Data(#"{"anime_id":1,"anime_url":"test","title":"Test","poster":{"medium":"//imgproxy.yani.tv/poster.jpg"}}"#.utf8))
        #expect(title.posterURL?.absoluteString == "https://imgproxy.yani.tv/poster.jpg")
    }

    @Test func removesDuplicateStudiosWithoutMergingDifferentVoices() throws {
        let url = try #require(URL(string: "https://example.test/stream"))
        let options = ["Озвучка AniLibria · Плеер CVH", "AniStar · Плеер CVH",
                       "Озвучка AniStar · Плеер CVH", "Другая студия · Плеер CVH"].enumerated().map {
            PlaybackOption(id: String($0.offset), source: "YummyAnime", label: $0.element, location: .direct(url))
        }
        #expect(uniqueDubbingOptions(options, excluding: ["AniLiberty", "AniStar"]).map(\.label) == ["Другая студия · Плеер CVH"])
    }

    @Test func skipButtonUsesValidEpisodeMarkersAndRemainingProgress() throws {
        let opening = PlaybackSegment(start: 30, stop: 120)
        let ending = PlaybackSegment(start: 1300, stop: 1390)
        #expect(activePlaybackSkip(opening: opening, ending: ending, position: 29, duration: 1440) == nil)
        let active = try #require(activePlaybackSkip(opening: opening, ending: ending, position: 75, duration: 1440))
        #expect(active.label == "Пропустить опенинг")
        #expect(active.remaining(at: 75) == 45)
        #expect(active.fraction(at: 75) == 0.5)
        #expect(activePlaybackSkip(opening: opening, ending: ending, position: 120, duration: 1440) == nil)
        #expect(activePlaybackSkip(opening: opening, ending: ending, position: 1320, duration: 1440)?.label == "Пропустить эндинг")
        #expect(activePlaybackSkip(opening: opening, ending: ending, position: 1320, duration: 1350) == nil)
        #expect(activePlaybackSkip(opening: PlaybackSegment(start: -1, stop: 90), ending: nil, position: 2, duration: 1440) == nil)
    }

    @Test func automaticSkipCountsPlaybackTimeAndFiresOncePerSegment() throws {
        let opening = ActivePlaybackSkip(label: "opening", start: 10, end: 100)
        var timer = PlaybackSkipCountdown()
        let result1 = timer.update(segment: opening, position: 10, advancing: true, delay: 3)
        #expect(!result1)
        let result2 = timer.update(segment: opening, position: 11, advancing: true, delay: 3)
        #expect(!result2)
        let result3 = timer.update(segment: opening, position: 11, advancing: false, delay: 3)
        #expect(!result3)
        #expect(timer.elapsed == 1)
        let result4 = timer.update(segment: opening, position: 12, advancing: true, delay: 3)
        #expect(!result4)
        let result5 = timer.update(segment: opening, position: 13, advancing: true, delay: 3)
        #expect(result5)
        let result6 = timer.update(segment: opening, position: 14, advancing: true, delay: 3)
        #expect(!result6)
        let result7 = timer.update(segment: nil, position: 100, advancing: true, delay: 3)
        #expect(!result7)
        #expect(timer.elapsed == 0)
        let result8 = timer.update(segment: opening, position: 10, advancing: true, delay: 0)
        #expect(result8)
        timer.reset()
        let result9 = timer.update(segment: opening, position: 10, advancing: true, delay: 3)
        #expect(!result9)
        let result10 = timer.update(segment: opening, position: 60, advancing: true, delay: 3)
        #expect(!result10)
        #expect(timer.elapsed == 0)
    }

    @Test func yummyVideoKeepsItsOwnOpeningAndEndingMarkers() throws {
        let json = #"{"video_id":42,"number":"1","hls_url":"https://yani.tv/video.m3u8","data":{"dubbing":"AniDUB"},"skips":{"opening":{"time":30,"length":90},"ending":{"time":"1320","length":"85"}}}"#
        let video = try JSONDecoder().decode(YummyVideo.self, from: Data(json.utf8))
        let option = try #require(video.unifiedOption(pageURL: nil, episode: 1))
        #expect(option.skipMarkers?.opening == PlaybackSegment(start: 30, stop: 120))
        #expect(option.skipMarkers?.ending == PlaybackSegment(start: 1320, stop: 1405))
        let invalid = try JSONDecoder().decode(PlaybackSkipMarkers.self, from: Data(#"{"opening":{"time":-1,"length":90},"ending":{"time":100,"length":0}}"#.utf8))
        #expect(!invalid.hasMarkers)
    }

    @Test func kodikSkipMarkersRequireTwoValidOrderedIntervals() throws {
        let html = #"playerSettings.skipButton = parseSkipButton("0:30-1:50,22:55-24:05", "anime");"#
        let marks = try #require(KodikPlaybackAPI.parseSkipMarkers(html))
        #expect(marks.opening == PlaybackSegment(start: 30, stop: 110))
        #expect(marks.ending == PlaybackSegment(start: 1375, stop: 1445))
        #expect(KodikPlaybackAPI.parseSkipMarkers(#"playerSettings.skipButton = parseSkipButton("0:30-1:50", "anime");"#) == nil)
        #expect(KodikPlaybackAPI.parseSkipMarkers(#"playerSettings.skipButton = parseSkipButton("2:00-1:50,22:55-24:05", "anime");"#) == nil)
    }

    @Test func decodesOpeningAndEndingTimes() throws {
        let json = #"{"id":"episode-1","ordinal":1,"opening":{"start":10,"stop":90},"ending":{"start":1200,"stop":1290}}"#
        let episode = try JSONDecoder().decode(Episode.self, from: Data(json.utf8))
        #expect(episode.opening?.start == 10)
        #expect(episode.opening?.stop == 90)
        #expect(episode.ending?.start == 1200)
        #expect(episode.ending?.stop == 1290)
        #expect(episode.catalogEpisode.opening == PlaybackSegment(start: 10, stop: 90))
        #expect(episode.catalogEpisode.ending == PlaybackSegment(start: 1200, stop: 1290))
    }

    @Test func catalogAdapterPreservesEpisodesAndDirectStreams() async throws {
        let json = #"{"id":"e1","ordinal":1,"hls_720":"https://example.test/720.m3u8","hls_480":"https://example.test/480.m3u8"}"#
        let episode = try JSONDecoder().decode(Episode.self, from: Data(json.utf8))
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil),
                              year: nil, poster: nil, description: nil, episodes: [episode])
        let source = CatalogPlaybackSource.aniLiberty(release)
        let result = try await CatalogPlaybackAPI.nativeEpisodes(for: release, fetchDetail: { id in
            #expect(id == release.id)
            return release
        })
        let mapped = try #require(result.first)
        #expect(mapped.number == 1)
        #expect(mapped.options.map(\.label) == ["720p", "480p"])
        let options = try await CatalogPlaybackAPI.options(for: mapped, source: source)
        let option = try #require(options.first)
        let expectedURL = try #require(URL(string: "https://example.test/720.m3u8"))
        #expect(try await CatalogPlaybackAPI.resolve(option) == .direct(expectedURL))
    }

    @Test func mergesExtraProviderEpisodesWithoutLosingPrimaryIdentity() throws {
        let url = try #require(URL(string: "https://example.test/player"))
        let native = PlaybackOption(id: "native", source: "AniLiberty", label: "720p", location: .direct(url))
        let external = PlaybackOption(id: "external", source: "YummyAnime", label: "Voice", location: .embedded(url))
        let first = CatalogEpisode(id: "aniliberty:1", number: 1, options: [native])
        let matched = CatalogEpisode(id: "yummy:1", number: 1, options: [external])
        let extra = CatalogEpisode(id: "yummy:2", number: 2, options: [external])

        let merged = mergeCatalogEpisodes(primary: [first], additional: [extra, matched])
        #expect(merged.map(\.number) == [1, 2])
        #expect(merged[0].id == first.id)
        #expect(merged[0].displayTitle == first.displayTitle)
        #expect(merged[0].options == [native, external])
        #expect(merged[1].id == extra.id)
    }

    @Test func cvhUsesDisplayLabelAndToleratesStringEpisodeAndNumericID() throws {
        let json = #"{"vt":"temporary","items":[{"vkId":123,"voiceStudio":"SHIZA Project","voiceType":"Озвучка","episode":"1"},{"vkId":"123","voiceStudio":"SHIZA Project","episode":1},{"vkId":"456","voiceStudio":"SHIZA Project","episode":2},{"vkId":"789","voiceStudio":"AniMedia","episode":1}]}"#
        let playlist = try JSONDecoder().decode(CVHPlaybackAPI.Playlist.self, from: Data(json.utf8))
        #expect(CVHPlaybackAPI.videoID(in: playlist, studio: "shiza-project-code", episode: 1, label: "Озвучка SHIZA Project") == "123")
        #expect(CVHPlaybackAPI.videoID(in: playlist, studio: "", episode: 2, label: "SHIZA Project") == "456")
        #expect(CVHPlaybackAPI.videoID(in: playlist, studio: "", episode: 3, label: "SHIZA Project") == nil)
        #expect(CVHPlaybackAPI.videoID(in: playlist, studio: "unknown", episode: 1, label: "Unknown") == nil)
    }

    @Test func cvhDoesNotSelectRestrictedOrAmbiguousEntries() throws {
        let restricted = #"{"tags":[5],"items":[]}"#
        let blocked = try JSONDecoder().decode(CVHPlaybackAPI.Playlist.self, from: Data(restricted.utf8))
        #expect(blocked.isRegionDenied)
        #expect(CVHPlaybackAPI.videoID(in: blocked, studio: "SHIZA Project", episode: 1) == nil)
        let available = #"{"tags":[5],"items":[{"vkId":"123","voiceStudio":"SHIZA Project","episode":1}]}"#
        let populated = try JSONDecoder().decode(CVHPlaybackAPI.Playlist.self, from: Data(available.utf8))
        #expect(!populated.isRegionDenied)
        #expect(CVHPlaybackAPI.videoID(in: populated, studio: "SHIZA Project", episode: 1) == "123")
        #expect(CVHPlaybackAPI.videoID(in: populated, studio: "SHIZA Project", episode: 2) == nil)
        let ambiguous = #"{"vt":"temporary","items":[{"vkId":"123","voiceStudio":"SHIZA Project","episode":1},{"vkId":"456","voiceStudio":"SHIZA Project","episode":1},{"vkId":"789","voiceStudio":"Other"}]}"#
        let playlist = try JSONDecoder().decode(CVHPlaybackAPI.Playlist.self, from: Data(ambiguous.utf8))
        #expect(CVHPlaybackAPI.videoID(in: playlist, studio: "code", episode: 1, label: "SHIZA Project") == nil)
        #expect(CVHPlaybackAPI.videoID(in: playlist, studio: "Other", episode: 1) == nil)
    }

    @Test func cvhSelectsOnlyAnUnambiguousStudioAndEpisode() throws {
        let json = #"{"vt":"temporary","items":[{"vkId":"123","voiceStudio":"AniStar","episode":1},{"vkId":"456","voiceStudio":"AniStar","episode":2},{"vkId":"789","voiceStudio":"Other","episode":1}]}"#
        let playlist = try JSONDecoder().decode(CVHPlaybackAPI.Playlist.self, from: Data(json.utf8))
        #expect(CVHPlaybackAPI.videoID(in: playlist, studio: "anistar", episode: 2) == "456")
        #expect(CVHPlaybackAPI.videoID(in: playlist, studio: "Missing", episode: 1) == nil)
        #expect(CVHPlaybackAPI.videoID(in: playlist, studio: "АниСтар", episode: 2) == "456")
        #expect(CVHPlaybackAPI.videoID(in: playlist, studio: "АниСтар", episode: 3) == nil)
        let ambiguousJSON = #"{"vt":"temporary","items":[{"vkId":"123","voiceStudio":"AniStar","episode":1},{"vkId":"456","voiceStudio":"AniStar","episode":1}]}"#
        let ambiguous = try JSONDecoder().decode(CVHPlaybackAPI.Playlist.self, from: Data(ambiguousJSON.utf8))
        #expect(CVHPlaybackAPI.videoID(in: ambiguous, studio: "AniStar", episode: 1) == nil)
    }
}

@MainActor
private struct TestPlaybackProvider: PlaybackProviding {
    let episode: CatalogEpisode
    var discoveryDiagnostics: [String] = []

    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode] { [episode] }
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] {
        episode.options
    }
    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation { option.location }
}

@MainActor
private final class HistoryLaunchProvider: PlaybackProviding {
    let episodes: [CatalogEpisode]
    var failFirst: Bool
    init(episodes: [CatalogEpisode], failFirst: Bool = false) {
        self.episodes = episodes
        self.failFirst = failFirst
    }
    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode] {
        if failFirst {
            failFirst = false
            throw URLError(.timedOut)
        }
        return episodes
    }
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] { episode.options }
    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation { option.location }
}

@MainActor
private final class ConcurrentVoiceProvider: PlaybackProviding {
    let episode: CatalogEpisode
    private(set) var active = 0
    private(set) var peak = 0
    private(set) var started: [String] = []
    private(set) var cancelled: [String] = []

    init(episode: CatalogEpisode) { self.episode = episode }
    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode] { [episode] }
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] { episode.options }
    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation {
        started.append(option.id)
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        do {
            try await Task.sleep(for: option.id == "fast" ? .milliseconds(20) : .milliseconds(500))
        } catch {
            cancelled.append(option.id)
            throw error
        }
        guard option.id == "fast" else { throw URLError(.timedOut) }
        return .direct(URL(string: "https://example.test/fast.m3u8")!)
    }
}

@MainActor
private struct QualityPlaybackProvider: PlaybackProviding {
    let episode: CatalogEpisode
    let media: ResolvedNativeMedia

    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode] { [episode] }
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] { episode.options }
    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation { .direct(media.url) }
    func resolveNativeMedia(_ option: PlaybackOption) async throws -> ResolvedNativeMedia { media }
}

@MainActor
private final class StagedVoiceProvider: PlaybackProviding {
    let episode: CatalogEpisode
    let cached: PlaybackOption
    let incoming: PlaybackOption
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var preloads = 0

    init(episode: CatalogEpisode, cached: PlaybackOption, incoming: PlaybackOption) {
        self.episode = episode
        self.cached = cached
        self.incoming = incoming
    }

    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode] { [episode] }
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] {
        try await options(for: episode, source: source, publish: { _ in })
    }
    func cachedOptions(for episode: CatalogEpisode, source: CatalogPlaybackSource) -> [PlaybackOption]? { [cached] }
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource,
                 publish: ([PlaybackOption]) -> Void) async throws -> [PlaybackOption] {
        preloads += 1
        await withCheckedContinuation { gate = $0 }
        publish([cached, incoming])
        return [cached, incoming]
    }
    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation { option.location }

    func finish() {
        gate?.resume()
        gate = nil
    }
}

@MainActor
struct PlaybackSessionTests {
    @Test func upcomingEpisodeRemainsVisibleAndCannotStartPlayback() async throws {
        let future = Date().addingTimeInterval(86_400)
        let date = future.ISO8601Format(.init(timeZoneSeparator: .colon, includingFractionalSeconds: true))
        let json = """
        {"id":63293,"name":"Hotaru no Yomeiri","russian":"Свадьба светлячков",
        "status":"ongoing","episodes":12,"episodes_aired":9,"aired_on":"2026-10-09","next_episode_at":"\(date)"}
        """
        let schedule = try JSONDecoder().decode(ReleaseSchedule.self, from: Data(json.utf8))
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Свадьба светлячков",
                                 english: nil, year: 2026, posterURL: nil)
        #expect(schedule.matches(CatalogTitleMetadata(title)))
        #expect(schedule.upcoming(9) == nil)
        #expect(schedule.upcoming(10)?.date != nil)
        #expect(schedule.upcoming(11)?.date == nil)
        #expect(schedule.upcoming(10, at: future.addingTimeInterval(1)) == nil)

        let episode = CatalogEpisode(id: "animego:42:episode:10", number: 10, options: [])
        let session = PlaybackSession(source: .animeGo(title), provider: TestPlaybackProvider(episode: episode),
                                      history: WatchHistory(defaults: nil))
        defer { session.stop() }
        await session.loadReleaseSchedule(knownID: nil, fetch: { schedule })
        #expect(session.displayedEpisodes.map(\.id) == ["scheduled:10"])
        await session.load()
        #expect(session.displayedEpisodes == [episode])
        #expect(session.playableEpisodes.isEmpty)
        await session.open(episode)
        #expect(!session.showingPlayer)
    }

    @Test func catalogPublishesEpisodesInProviderOrder() async throws {
        let title = "Пример релиза"
        let liberty = Release(id: 1, shikimori: nil, name: .init(main: title, english: nil), year: 2026,
                              poster: nil, description: nil, episodes: nil)
        let animeGo = AnimeGoTitle(path: "/anime/sample-42", title: title, english: nil, year: 2026, posterURL: nil)
        let yummy = try JSONDecoder().decode(YummyTitle.self, from: Data(
            #"{"anime_id":42,"anime_url":"sample-release","title":"Пример релиза","year":2026}"#.utf8))
        var events: [String] = []
        let provider = CatalogPlaybackProvider(animeGo: animeGo, yummy: yummy, loadEpisodes: { source in
            let id = source.metadata.provider.rawValue
            events.append("load " + id)
            let option = PlaybackOption(id: id, source: id, label: id, location: .direct(URL(string: "https://example.test/stream.m3u8")!))
            return [CatalogEpisode(id: id, number: 1, options: [option])]
        }, searchAnimeGo: { _ in
            Issue.record("Unexpected search when a matching title is already known")
            return []
        })
        let episodes = try await provider.episodes(for: .aniLiberty(liberty)) { values in
            if let last = values.first?.options.last { events.append("publish " + last.id) }
        }
        #expect(events == ["load AniLiberty", "publish AniLiberty", "load AnimeGo", "publish AnimeGo",
                           "load YummyAnime", "publish YummyAnime"])
        #expect(episodes.first?.id == "AniLiberty")
        #expect(episodes.first?.options.count == 3)
    }

    @Test func cachedVoiceStartsAndNewVoiceAppearsWithoutReplacingPlayback() async throws {
        let url = try #require(URL(string: "https://example.test/stream.m3u8"))
        let cached = PlaybackOption(id: "cached", source: "AnimeGo", label: "AniDUB", location: .direct(url))
        let incoming = PlaybackOption(id: "incoming", source: "YummyAnime", label: "SHIZA Project", location: .direct(url))
        let episode = CatalogEpisode(id: "episode", number: 1, options: [])
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        let provider = StagedVoiceProvider(episode: episode, cached: cached, incoming: incoming)
        let session = PlaybackSession(source: .animeGo(title), provider: provider,
                                      history: WatchHistory(defaults: nil), prepare: { _, _, _, _ in })
        defer {
            provider.finish()
            session.stop()
        }
        await session.load()
        for _ in 0..<100 where provider.preloads == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(provider.preloads == 1)
        await session.open(episode)
        #expect(session.selectedOption == cached)
        #expect(session.options == [cached])
        #expect(session.discoveringVoices)

        provider.finish()
        for _ in 0..<100 where session.discoveringVoices { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.options == [cached, incoming])
        #expect(session.selectedOption == cached)
    }

    @Test func episodeKeepsSitesWhenAProviderLoadsVoicesSeparately() async throws {
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        let animeGo = try await CatalogPlaybackAPI.animeGoEpisodes(for: title, fetchEpisodes: { [1, 2] })
        let url = try #require(URL(string: "https://example.test/stream.m3u8"))
        let native = PlaybackOption(id: "aniliberty:one", source: "AniLiberty", label: "1080p", location: .direct(url))
        let alternate = PlaybackOption(id: "yummy:one", source: "YummyAnime", label: "AniDUB", location: .direct(url))
        let releaseEpisode = CatalogEpisode(id: "primary", number: 1, options: [native, alternate])
        let episodes = mergeCatalogEpisodes(primary: [releaseEpisode], additional: animeGo)

        #expect(episodes.first?.playbackSites == [.aniLiberty, .animeGo, .yummy])
        #expect(episodes.first?.options == [native, alternate])
        #expect(episodes.last?.playbackSites == [.animeGo])
        #expect(episodes.last?.options.isEmpty == true)
    }

    @Test func animeGoRecoversFirstEpisodeFromIndependentCatalogueResponse() async throws {
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        let url = try #require(URL(string: "https://aniboom.one/example"))
        let voice = AnimeGoVoice(name: "AniDUB", embedURL: url)
        var calls = 0
        let episodes = try await CatalogPlaybackAPI.animeGoEpisodes(for: title, fetchEpisodes: {
            throw NSError(domain: "AnimeGo.HTTP", code: 500)
        }, fetchFirstVoices: {
            calls += 1
            return [voice]
        })
        #expect(calls == 1)
        let episode = try #require(episodes.first)
        #expect(episode.number == 1)
        #expect(episode.options.first?.isNative == true)
        let options = try await CatalogPlaybackAPI.options(for: episode, source: .animeGo(title))
        #expect(options == episode.options)
    }

    @Test func animeGoNeverTriesFirstEpisodeFallbackAfterDenial() async throws {
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        for status in [401, 403, 429, 451] {
            var calls = 0
            do {
                _ = try await CatalogPlaybackAPI.animeGoEpisodes(for: title, fetchEpisodes: {
                    throw NSError(domain: "AnimeGo.HTTP", code: status)
                }, fetchFirstVoices: {
                    calls += 1
                    return []
                })
                Issue.record("Expected explicit provider refusal")
            } catch {
                #expect((error as NSError).code == status)
            }
            #expect(calls == 0)
        }
    }

    @Test func fullDiagnosticReportRetainsAnimeGoFailureEvenWithWorkingOtherProvider() async throws {
        let media = try #require(URL(string: "https://example.test/stream.m3u8"))
        let option = PlaybackOption(id: "yummy:1", source: "YummyAnime", label: "Example Studio", location: .direct(media))
        let episode = CatalogEpisode(id: "episode", number: 1, options: [option])
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        let provider = TestPlaybackProvider(episode: episode, discoveryDiagnostics: ["AnimeGo / серии: AnimeGo.CatalogPageHTTP (500)"])
        let session = PlaybackSession(source: .animeGo(title), provider: provider,
                                      history: WatchHistory(defaults: nil), prepare: { _, _, _, _ in })
        await session.load()
        await session.open(episode)
        #expect(session.error == nil)
        #expect(session.playbackDiagnosticReport == nil)
        #expect(session.completeDiagnosticReport.contains("AnimeGo.CatalogPageHTTP (500)"))
        #expect(session.completeDiagnosticReport.contains("Выбранный источник: YummyAnime"))
        #expect(!session.completeDiagnosticReport.contains(media.absoluteString))
        session.closePlayer()
    }

    @Test func metadataOnlyVoicesIncludeFailureExplanation() async throws {
        let page = try #require(URL(string: "https://old.yummyani.me/catalog/item/example"))
        let embed = try #require(URL(string: "https://alloha.yani.tv/example"))
        let option = PlaybackOption(id: "yummy:1", source: "YummyAnime", label: "Example Studio",
            location: .website(.init(provider: .yummy, pageURL: page, episode: 1, studio: "Example Studio", player: "Alloha", embedURL: embed)))
        let episode = CatalogEpisode(id: "episode", number: 1, options: [option])
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        let session = PlaybackSession(source: .animeGo(title), provider: TestPlaybackProvider(episode: episode),
                                      history: WatchHistory(defaults: nil))
        await session.load()
        await session.open(episode)
        #expect(session.nativeOptions.isEmpty)
        #expect(session.voiceFailureReport.contains("прямой поток не предоставлен"))
        #expect(session.playbackDiagnosticReport?.contains("Причины по озвучкам") == true)
        session.closePlayer()
    }

    @Test func automaticPlaybackResolvesVoicesInParallelAndCancelsAfterSuccess() async throws {
        let options = ["slow1", "slow2", "fast", "slow3", "slow4", "slow5"].map { id in
            PlaybackOption(id: id, source: "AnimeGo", label: id,
                           location: .deferred(PlaybackReference(resolver: .animeGo, url: URL(string: "https://aniboom.one/" + id)!)))
        }
        let episode = CatalogEpisode(id: "episode", number: 1, options: options)
        let provider = ConcurrentVoiceProvider(episode: episode)
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        var prepared: [URL] = []
        let session = PlaybackSession(source: .animeGo(title), provider: provider,
                                      history: WatchHistory(defaults: nil), prepare: { url, _, _, _ in
            prepared.append(url)
        })
        await session.load()
        await session.open(episode)
        #expect(provider.peak > 1)
        #expect(provider.peak <= 4)
        #expect(provider.active == 0)
        #expect(session.selectedOption?.id == "fast")
        #expect(prepared.count == 1)
        #expect(session.error == nil)
        #expect(provider.cancelled.allSatisfy { !session.failedOptionIDs.contains($0) })
        session.closePlayer()
    }

    @Test func animeGoSynopsisDoesNotLeakStimulusAttributesWithGreaterThanSigns() {
        let html = """
        <div class="entity">
            <div class="description"
                data-action="click->spoiler#click keydown->spoiler#keydown"
                data-read-more-hide-mode-value="display"
                data-read-more-show-content-value='Развернуть'>
                <p>Первый абзац.</p>
                <div data-action='click->read-more#toggle'><p>Полный сюжет.</p></div>
            </div>
        </div>
        """
        #expect(AnimeGoSearch.parseDescription(html) == "Первый абзац.\n\nПолный сюжет.")
    }

    @Test func animeGoSynopsisUsesEntityDescriptionNotSEOOrOtherBlocks() {
        let html = """
        <meta name="description" content="Смотреть онлайн аниме — начало сюжета...">
        <div class="description">Постороннее описание</div>
        <div class="entity entity--anime">
            <div class="entity__title">Название</div>
            <div class="description-header">Описание</div>
            <div class="description"><div><p>Первый абзац.</p><p>Второй абзац.</p></div><p>Полное окончание истории.</p></div>
            <div class="screenshots">Скриншоты</div>
        </div>
        <div class="description">Подвал</div>
        """
        #expect(AnimeGoSearch.parseDescription(html) == "Первый абзац.\n\nВторой абзац.\n\nПолное окончание истории.")
    }

    @Test func animeGoSynopsisPrefersFullTextAndDecodesMarkup() {
        let html = """
        <meta property="og:description" content="Краткая версия">
        <div class="anime-description"><div><p>Первый &amp; второй.</p></div><p>Герой &#x2014; в пути.</p></div>
        <div>Посторонний текст</div>
        """
        #expect(AnimeGoSearch.parseDescription(html) == "Первый & второй.\n\nГерой — в пути.")
        #expect(AnimeGoSearch.parseDescription(#"<meta content="История &laquo;героя&raquo;" property="og:description">"#) == "История «героя»")
        #expect(AnimeGoSearch.parseDescription("<script><div class='anime-description'>Fake</div></script>") == nil)
    }

    @Test func animeGoDescriptionUpdatesCardWithoutLoadingPlayback() async throws {
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        let session = PlaybackSession(source: .animeGo(title), history: WatchHistory(defaults: nil))
        #expect(session.presentation.description == nil)
        await session.loadDescription { request in
            let url = try #require(request.url)
            #expect(url.path == title.path)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data("<div itemprop='description'>Описание тайтла.</div>".utf8), response)
        }
        #expect(session.presentation.description == "Описание тайтла.")
        #expect(!session.loading)
        #expect(!session.showingPlayer)
        #expect(session.error == nil)
        await session.loadDescription { _ in
            Issue.record("Already loaded synopsis should not be requested again")
            throw URLError(.badServerResponse)
        }
    }

    @Test func animeGoSynopsisRejectsWrongTitleAndDenial() async throws {
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        let html = Data("<div itemprop='description'>Other title</div>".utf8)
        let wrong = try #require(URL(string: "https://animego.me/anime/other-43"))
        do {
            _ = try await AnimeGoSearch.description(for: title) { _ in
                let response = try #require(HTTPURLResponse(url: wrong, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (html, response)
            }
            Issue.record("Wrong title accepted")
        } catch { #expect((error as NSError).code == URLError.cannotParseResponse.rawValue) }
        let session = PlaybackSession(source: .animeGo(title), history: WatchHistory(defaults: nil))
        await session.loadDescription { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil))
            return (html, response)
        }
        #expect(session.presentation.description == nil)
        #expect(session.error == nil)
    }

    @Test func historyAutostartShowsPlayerBeforeLoadingAndResumesSavedEpisode() async throws {
        let media = try #require(URL(string: "https://example.test/first.m3u8"))
        let secondMedia = try #require(URL(string: "https://example.test/second.m3u8"))
        let option = PlaybackOption(id: "one", source: "AnimeGo", label: "AniDUB", location: .direct(media))
        let second = PlaybackOption(id: "two", source: "AnimeGo", label: "AniDUB", location: .direct(secondMedia))
        let first = CatalogEpisode(id: "episode1", number: 1, options: [option])
        let saved = CatalogEpisode(id: "episode2", number: 2, options: [second])
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        let history = WatchHistory(defaults: nil)
        history.save(WatchProgress(releaseID: 1, title: "Test", poster: nil, episodeID: saved.id,
                                   episodeNumber: 2, position: 125, duration: 1400,
                                   voice: second.historyVoice, completedEpisodeIDs: [], updatedAt: Date()))
        let provider = HistoryLaunchProvider(episodes: [first, saved])
        var positions: [Double] = []
        let session = PlaybackSession(source: .aniLiberty(release), provider: provider,
                                      history: history, autoStart: true, prepare: { _, _, position, _ in
            positions.append(position)
        })
        #expect(session.showingPlayer)
        #expect(session.loading)
        #expect(session.episodes.isEmpty)
        await session.startPlaybackFromHistory()
        #expect(session.showingPlayer)
        #expect(!session.loading)
        #expect(session.selectedEpisode == saved)
        #expect(session.selectedOption == second)
        #expect(positions == [125])
        session.closePlayer()
    }

    @Test func completedEpisodeRestartsAndOtherEpisodeResumesAfterReset() async throws {
        let media = URL(string: "https://example.test/stream.m3u8")!
        let option = PlaybackOption(id: "native", source: "AniLiberty", label: "720p", location: .direct(media))
        let first = CatalogEpisode(id: "aniliberty:one", number: 1, options: [option])
        let second = CatalogEpisode(id: "aniliberty:two", number: 2, options: [option])
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        let suite = "Smotri.watchReset.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = WatchHistory(defaults: defaults)
        history.save(WatchProgress(releaseID: 1, title: "Test", episodeID: "one", episodeNumber: 1,
                                   position: 1350, duration: 1400, completedEpisodeIDs: ["one"], updatedAt: Date()))
        history.save(WatchProgress(releaseID: 1, title: "Test", episodeID: "two", episodeNumber: 2,
                                   position: 350, duration: 1400, completedEpisodeIDs: ["one"], updatedAt: Date()))
        history.save(WatchProgress(releaseID: 2, title: "Other", episodeID: "other", episodeNumber: 1,
                                   position: 50, duration: 1400, completedEpisodeIDs: [], updatedAt: Date()))
        var positions: [Double] = []
        let session = PlaybackSession(source: .aniLiberty(release), provider: HistoryLaunchProvider(episodes: [first, second]),
                                      history: history, prepare: { _, _, position, _ in positions.append(position) })
        await session.load()
        #expect(session.completedEpisodeIDs == [first.id])
        #expect(session.episodeProgress[second.id] == 0.25)
        await session.open(first)
        #expect(session.completedEpisodeIDs.isEmpty)
        #expect(history.progress(for: 1)?.position(for: "one")?.position == 0)
        #expect(history.progress(for: 1)?.position(for: "two")?.position == 350)
        #expect(WatchHistory(defaults: defaults).progress(for: 1)?.isCompleted("one") == false)
        await session.open(second)
        #expect(positions == [0, 350])
        session.closePlayer()
        session.resetTitleHistory()
        #expect(session.titleProgress == nil)
        #expect(session.completedEpisodeIDs.isEmpty)
        #expect(session.episodeProgress.isEmpty)
        #expect(history.progress(for: 2) != nil)
        let reopened = WatchHistory(defaults: defaults)
        #expect(reopened.progress(for: 1) == nil)
        #expect(reopened.progress(for: 2) != nil)
        await session.open(second)
        #expect(positions == [0, 350, 0])
        session.closePlayer()
    }

    @Test func restartingEpisodeKeepsOtherCompletedEpisodesAndNewPartialPosition() throws {
        let history = WatchHistory(defaults: nil)
        history.save(WatchProgress(releaseID: 1, title: "Test", episodeID: "one", episodeNumber: 1,
                                   position: 1000, duration: 1000, completedEpisodeIDs: ["one"], updatedAt: Date()))
        history.save(WatchProgress(releaseID: 1, title: "Test", episodeID: "two", episodeNumber: 2,
                                   position: 1000, duration: 1000, completedEpisodeIDs: ["one", "two"], updatedAt: Date()))
        history.restartCompletedEpisode(releaseID: 1, episodeID: "one", episodeNumber: 1)
        let restarted = try #require(history.progress(for: 1))
        #expect(restarted.completedEpisodeIDs == ["two"])
        #expect(restarted.episodeID == "one")
        #expect(restarted.position == 0)
        #expect(restarted.position(for: "two")?.position == 1000)
        history.save(WatchProgress(releaseID: 1, title: "Test", episodeID: "one", episodeNumber: 1,
                                   position: 120, duration: 1000, completedEpisodeIDs: ["two"], updatedAt: Date()))
        history.restartCompletedEpisode(releaseID: 1, episodeID: "one", episodeNumber: 1)
        #expect(history.progress(for: 1)?.resumePosition(for: "one") == 120)
        #expect(history.progress(for: 1)?.isCompleted("two") == true)
    }

    @Test func relatedSeasonsExcludeAlreadyRepresentedReleasesWithoutLosingOtherSeasons() throws {
        let releases = [
            Release(id: 1, shikimori: .init(id: 101), name: .init(main: "Первый сезон", english: "First Season"), year: 2022, poster: nil, description: nil, episodes: nil),
            Release(id: 2, shikimori: nil, name: .init(main: "Второй сезон", english: "Second Season"), year: 2024, poster: nil, description: nil, episodes: nil)
        ]
        let related: [ShikimoriRelated.Anime] = [
            .init(id: 101, name: "First Season", russian: "Первый сезон"),
            .init(id: 102, name: "Second Season", russian: "Второй сезон"),
            .init(id: 103, name: "Third Season", russian: "Третий сезон"),
            .init(id: 103, name: "Third Season", russian: "Третий сезон"),
            .init(id: 104, name: "First Season", russian: "Первый сезон"),
            .init(id: 105, name: "Current", russian: nil)
        ]
        #expect(unrepresentedRelatedSeasons(related, releases: releases, currentID: 105).map(\.id) == [103, 104])
    }

    @Test func oldWatchProgressDecodesWithoutPerEpisodePositions() throws {
        let old = #"{"releaseID":1,"title":"Test","episodeID":"one","episodeNumber":1,"position":120,"duration":1200,"completedEpisodeIDs":[],"updatedAt":0}"#
        let progress = try JSONDecoder().decode(WatchProgress.self, from: Data(old.utf8))
        #expect(progress.episodePositions == nil)
        #expect(progress.resumePosition(for: "one") == 120)
        #expect(progress.resumePosition(for: "two") == 0)
    }

    @Test func normalCatalogLaunchStillOpensDetailsAndHistoryRetryLoadsEpisodes() async throws {
        let option = PlaybackOption(id: "one", source: "AnimeGo", label: "AniDUB", location: .direct(URL(string: "https://example.test/video.m3u8")!))
        let episode = CatalogEpisode(id: "episode", number: 1, options: [option])
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        let provider = HistoryLaunchProvider(episodes: [episode], failFirst: true)
        let normal = PlaybackSession(source: .aniLiberty(release), provider: provider, history: WatchHistory(defaults: nil))
        #expect(!normal.showingPlayer)
        #expect(!normal.loading)
        let direct = PlaybackSession(source: .aniLiberty(release), provider: provider,
                                     history: WatchHistory(defaults: nil), autoStart: true, prepare: { _, _, _, _ in })
        await direct.startPlaybackFromHistory()
        #expect(direct.showingPlayer)
        #expect(direct.error != nil)
        #expect(!direct.loading)
        await direct.retryUnavailable()
        #expect(direct.selectedEpisode == episode)
        #expect(direct.error == nil)
        direct.closePlayer()
    }

    @Test func metadataCacheExpiresAndRefreshInvalidatesOnlyMatchingEntries() {
        let start = Date(timeIntervalSince1970: 100)
        var cache = PlaybackMetadataCache<String, [String]>(capacity: 3)
        cache.insert(["AniDUB"], for: "title1:episode1", ttl: 90, now: start)
        cache.insert(["AniStar"], for: "title1:episode2", ttl: 90, now: start)
        cache.insert(["Other"], for: "title2:episode1", ttl: 90, now: start)
        #expect(cache.value(for: "title1:episode1", now: start.addingTimeInterval(10)) == ["AniDUB"])
        cache.remove { $0.hasPrefix("title1:") }
        #expect(cache.value(for: "title1:episode1", now: start) == nil)
        #expect(cache.value(for: "title1:episode2", now: start) == nil)
        #expect(cache.value(for: "title2:episode1", now: start) == ["Other"])
        #expect(cache.value(for: "title2:episode1", now: start.addingTimeInterval(90)) == nil)
    }

    @Test func metadataCacheEvictsOldestExpiryAtCapacity() {
        let start = Date(timeIntervalSince1970: 100)
        var cache = PlaybackMetadataCache<Int, String>(capacity: 2)
        cache.insert("first", for: 1, ttl: 10, now: start)
        cache.insert("second", for: 2, ttl: 20, now: start)
        cache.insert("third", for: 3, ttl: 30, now: start)
        #expect(cache.value(for: 1, now: start) == nil)
        #expect(cache.value(for: 2, now: start) == "second")
        #expect(cache.value(for: 3, now: start) == "third")
    }

    @Test func selectingCurrentVoiceDoesNotResolveOrPrepareAgain() async throws {
        let media = try #require(URL(string: "https://example.test/first.m3u8"))
        let alternate = try #require(URL(string: "https://example.test/second.m3u8"))
        let current = PlaybackOption(id: "one", source: "AnimeGo", label: "AniDUB", location: .direct(media))
        let otherQuality = PlaybackOption(id: "two", source: "YummyAnime", label: "AniDUB", location: .direct(alternate))
        let episode = CatalogEpisode(id: "episode", number: 1, options: [current, otherQuality])
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        var prepared: [URL] = []
        let session = PlaybackSession(source: .aniLiberty(release), provider: TestPlaybackProvider(episode: episode),
                                      history: WatchHistory(defaults: nil), prepare: { url, _, _, _ in prepared.append(url) })
        await session.load()
        await session.open(episode)
        let group = try #require(session.voiceGroups.first)
        let selected = try #require(session.selectedOption)
        #expect(session.preferredOption(for: group) == selected)
        await session.select(selected)
        #expect(prepared.count == 1)
        #expect(session.selectedOption == selected)
        #expect(session.error == nil)
        #expect(!session.loading)
        await session.select(otherQuality)
        #expect(prepared.count == 2)
        #expect(session.selectedOption == otherQuality)
        session.closePlayer()
    }

    @Test func unavailableVoicesAreHiddenUntilExpanded() async throws {
        let good = PlaybackOption(id: "good", source: "AnimeGo", label: "AniDUB", location: .direct(URL(string: "https://example.test/good.m3u8")!))
        let failed = PlaybackOption(id: "failed", source: "YummyAnime", label: "SHIZA Project", location: .direct(URL(string: "https://example.test/failed.m3u8")!))
        let web = PlaybackOption(id: "web", source: "AnimeGo", label: "Other", location: .website(.init(provider: .animeGo, pageURL: URL(string: "https://animego.me/anime/sample-42"), episode: 1, studio: "Other", player: "Web", embedURL: nil)))
        let episode = CatalogEpisode(id: "episode", number: 1, options: [good, failed, web])
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        let session = PlaybackSession(source: .aniLiberty(release), provider: TestPlaybackProvider(episode: episode),
                                      history: WatchHistory(defaults: nil), prepare: { _, _, _, _ in })
        await session.load()
        await session.open(episode)
        session.failedOptionIDs.insert(failed.id)
        #expect(session.visibleVoiceGroups.map(\.name) == ["AniDUB"])
        #expect(session.unavailableVoiceCount == 2)
        session.showUnavailableVoices = true
        #expect(Set(session.visibleVoiceGroups.map(\.name)) == Set(["AniDUB", "SHIZA Project", "Other"]))
        session.showUnavailableVoices = false
        #expect(session.visibleVoiceGroups.count == 1)
        session.closePlayer()
    }

    @Test func untestedDirectStreamWinsOverDeferredSameStudio() throws {
        let ref = PlaybackReference(resolver: .animeGo, url: URL(string: "https://aniboom.one/example")!)
        let deferred = PlaybackOption(id: "deferred", source: "AnimeGo", label: "AniDUB", location: .deferred(ref))
        let direct = PlaybackOption(id: "direct", source: "YummyAnime", label: "AniDUB", location: .direct(URL(string: "https://example.test/direct.m3u8")!))
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        let session = PlaybackSession(source: .aniLiberty(release), history: WatchHistory(defaults: nil))
        session.options = [deferred, direct]
        let group = try #require(session.voiceGroups.first)
        #expect(session.preferredOption(for: group) == direct)
        session.verifiedOptionIDs.insert(deferred.id)
        #expect(session.preferredOption(for: group) == deferred)
    }

    @Test func currentKodikOriginProducesNativeReferences() throws {
        let html = """
        <button data-provider-title="Kodik" data-player="//kodikplayer.com/seria/1/example/720p" data-translation-title="AniDUB"></button>
        <button data-provider-title="Kodik" data-player="https://kodikplayer.com/seria/2/example/720p" data-translation-title="AniStar"></button>
        """
        let voices = AnimeGoAPI.parseVoices(html)
        let page = try #require(URL(string: "https://animego.me/anime/sample-42"))
        let options = CatalogPlaybackAPI.unifiedOptions(for: voices, animeID: "42", episode: 1, pageURL: page)
        #expect(Set(options.map(\.studio)) == Set(["AniDUB", "AniStar"]))
        #expect(options.allSatisfy { $0.isNative && $0.engine == .kodik })
        for option in options {
            guard case .deferred(let reference) = option.location else { Issue.record("Missing native reference"); continue }
            #expect(reference.catalogPage == page)
            #expect(reference.resolver == .kodik)
            #expect(reference.url.host == "kodikplayer.com")
        }
        for raw in ["https://kodikplayer.com.evil.example/player", "https://kodikplayer.com@evil.example/player", "http://kodikplayer.com/player", "https://kodikplayer.com:444/player"] {
            let url = try #require(URL(string: raw))
            #expect(!isKnownProviderEmbed(url))
        }
    }

    @Test func kodikIdentifiesProviderErrorPagesWithoutTryingToResolveMedia() throws {
        let embed = try #require(URL(string: "https://kodikplayer.com/seria/1/example/720p"))
        let cases = [
            ("<div>Извините, но данной <b>страницы</b> не существует</div>", "Kodik.PlayerPageNotFound", 404),
            ("<div>Доступ&nbsp;запрещён</div>", "Kodik.PlayerAccessDenied", 403),
            ("<html>Unexpected response</html>", "Kodik.PlayerParametersMissing", 11),
            ("<script>var urlParams = '{bad}';</script>", "Kodik.PlayerParametersInvalid", 12),
            (#"<script>var urlParams = '{"d":"animego.me"}';</script>"#, "Kodik.PlayerScriptMissing", 13)
        ]
        for (html, domain, code) in cases {
            do {
                _ = try KodikPlaybackAPI.parsePlayerPage(Data(html.utf8), embed: embed)
                Issue.record("Expected provider response error")
            } catch {
                #expect((error as NSError).domain == domain)
                #expect((error as NSError).code == code)
            }
        }
    }

    @Test func kodikAcceptsExtraMetadataAndSameOriginScript() throws {
        let embed = try #require(URL(string: "https://kodikplayer.com/seria/1/example/720p"))
        let html = #"<script>var urlParams = '{"d":"animego.me","version":2,"flag":true}';</script><script src='https://kodikplayer.com/assets/js/app.player.demo.js?v=2'></script>"#
        let parsed = try KodikPlaybackAPI.parsePlayerPage(Data(html.utf8), embed: embed)
        #expect(parsed.parameters["d"] == "animego.me")
        #expect(parsed.parameters["version"] == nil)
        #expect(parsed.scriptURL.host == "kodikplayer.com")
        let foreign = html.replacingOccurrences(of: "https://kodikplayer.com/assets", with: "https://evil.example/assets")
        #expect(throws: (any Error).self) { try KodikPlaybackAPI.parsePlayerPage(Data(foreign.utf8), embed: embed) }
    }

    @Test func kodikSeasonRequiresAnExplicitEpisodeAndVerifiesAdvertisedEmbed() throws {
        let season = try #require(URL(string: "https://kodikplayer.com/season/123/sample/720p?only_episode=true&only_season=true&episode=1"))
        let episode = try #require(URL(string: "https://kodikplayer.com/seria/456/actual/720p"))
        let html = """
        <input value='https://kodikplayer.com/seria/456/actual/720p' readonly class='get_code_copy_input'>
        """
        #expect(KodikPlaybackAPI.supports(season, episode: 1))
        #expect(!KodikPlaybackAPI.supports(season, episode: 2))
        #expect(!KodikPlaybackAPI.supports(try #require(URL(string: season.absoluteString + "&episode=2"))))
        let unrestricted = try #require(URL(string: "https://kodikplayer.com/season/123/sample/720p?episode=1"))
        #expect(!KodikPlaybackAPI.supports(unrestricted))
        #expect(try KodikPlaybackAPI.videoIdentityURL(in: html, embed: season) == episode)
        let foreign = html.replacingOccurrences(of: "kodikplayer.com", with: "kodik.info")
        #expect(throws: (any Error).self) { try KodikPlaybackAPI.videoIdentityURL(in: foreign, embed: season) }
        let ambiguous = html + html.replacingOccurrences(of: "/456/", with: "/457/")
        #expect(throws: (any Error).self) { try KodikPlaybackAPI.videoIdentityURL(in: ambiguous, embed: season) }

        let json = #"{"video_id":9,"number":"1","iframe_url":"https://kodikplayer.com/season/123/sample/720p?only_episode=true&only_season=true&episode=1","data":{"dubbing":"SHIZA Project","player":"Плеер Kodik"}}"#
        let video = try JSONDecoder().decode(YummyVideo.self, from: Data(json.utf8))
        let page = try #require(URL(string: "https://old.yummyani.me/catalog/item/example"))
        #expect(video.unifiedOption(pageURL: page, episode: 1)?.engine == .kodik)
        #expect(video.unifiedOption(pageURL: page, episode: 2)?.isNative == false)
    }

    @Test func kodikMediaResponseSelectsHighestValidHLS() throws {
        let data = Data(#"{"links":{"1080":[{"src":"https://evil.example/1080.m3u8"}],"720":[{"src":"//cloud.solodcdn.com/720.mp4:hls:manifest.m3u8"}],"360":[{"src":"https://cloud.kodik-storage.com/s/m/opaque/360.m3u8"}]}}"#.utf8)
        let url = try KodikPlaybackAPI.mediaURL(from: data)
        #expect(url.host == "cloud.solodcdn.com")
        #expect(url.path.contains("720.mp4"))
        let allQualities = try KodikPlaybackAPI.mediaURLs(from: data)
        #expect(Set(allQualities.keys) == [360, 720])
        #expect(allQualities[720] == url)
        #expect(allQualities[360]?.path == "/s/m/opaque/360.m3u8")
        let bad = Data(#"{"links":{"720":[{"src":"https://solodcdn.com.evil.example/video.m3u8"}]}}"#.utf8)
        #expect(throws: (any Error).self) { try KodikPlaybackAPI.mediaURL(from: bad) }
        let none = Data(#"{"error":"unavailable"}"#.utf8)
        #expect(throws: (any Error).self) { try KodikPlaybackAPI.mediaURL(from: none) }
    }

    @Test func rejectsWebsitePlaybackEvenForKnownOrigins() async throws {
        let media = try #require(URL(string: "https://example.test/video.m3u8"))
        let page = try #require(URL(string: "https://animego.me/anime/test-42"))
        let embed = try #require(URL(string: "https://kodikplayer.com/video/example"))
        let firstParty = try #require(URL(string: "https://animego.me/cdn-iframe/42/1/2"))
        let native = PlaybackOption(id: "native", source: "AnimeGo", label: "JAM CLUB", location: .direct(media))
        let web = PlaybackOption(id: "web", source: "AnimeGo", label: "AniDUB",
            location: .website(.init(provider: .animeGo, pageURL: page, episode: 1,
                                    studio: "AniDUB", player: "Kodik", embedURL: embed)))
        let other = PlaybackOption(id: "other", source: "AnimeGo", label: "AniStar",
            location: .website(.init(provider: .animeGo, pageURL: page, episode: 1,
                                    studio: "AniStar", player: "Other", embedURL: firstParty)))
        let episode = CatalogEpisode(id: "episode", number: 1, options: [native, web, other])
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        var prepared: [URL] = []
        let session = PlaybackSession(source: .aniLiberty(release), provider: TestPlaybackProvider(episode: episode),
                                      history: WatchHistory(defaults: nil), prepare: { url, _, _, _ in prepared.append(url) })
        await session.load()
        await session.open(episode)
        for option in [web, other] {
            let group = try #require(session.voiceGroups.first { $0.id == option.voiceKey })
            #expect(session.preferredOption(for: group) == nil)
            await session.select(option)
        }
        #expect(prepared == [media])
        #expect(session.selectedOption == native)
        #expect(session.embeddedURL == nil)
        session.closePlayer()
    }

    @Test func listsAdvertisedStudiosWithoutOfferingWebsitePlayback() async throws {
        let media = try #require(URL(string: "https://example.test/video.m3u8"))
        let page = try #require(URL(string: "https://animego.me/anime/test-42"))
        let embed = try #require(URL(string: "https://example.test/embed"))
        let native = PlaybackOption(id: "native", source: "AnimeGo", label: "JAM CLUB", location: .direct(media))
        let web = PlaybackOption(id: "web", source: "AnimeGo", label: "AniDUB",
            location: .website(.init(provider: .animeGo, pageURL: page, episode: 1,
                                    studio: "AniDUB", player: "Kodik", embedURL: embed)))
        let episode = CatalogEpisode(id: "episode", number: 1, options: [native, web])
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        let session = PlaybackSession(source: .aniLiberty(release), provider: TestPlaybackProvider(episode: episode),
                                      history: WatchHistory(defaults: nil), prepare: { _, _, _, _ in })
        await session.load()
        await session.open(episode)
        #expect(Set(session.voiceGroups.map(\.name)) == Set(["JAM CLUB", "AniDUB"]))
        #expect(session.nativeOptions == [native])
        let unavailable = try #require(session.voiceGroups.first { $0.name == "AniDUB" })
        #expect(session.preferredOption(for: unavailable) == nil)
        await session.select(web)
        #expect(session.selectedOption == native)
        #expect(session.embeddedURL == nil)
        session.closePlayer()
    }

    @Test func rejectsUnsupportedEmbeddedEpisode() async throws {
        let url = try #require(URL(string: "https://example.test/player"))
        let option = PlaybackOption(id: "option", source: "YummyAnime", label: "Тест", location: .embedded(url))
        let episode = CatalogEpisode(id: "episode", number: 1, options: [option])
        let title = try JSONDecoder().decode(YummyTitle.self,
            from: Data(#"{"anime_id":42,"anime_url":"sample","title":"Тест"}"#.utf8))
        let history = WatchHistory(defaults: nil)
        let session = PlaybackSession(source: .yummy(title), provider: TestPlaybackProvider(episode: episode),
                                      history: history)

        await session.load()
        #expect(session.episodes == [episode])
        await session.open(episode)
        #expect(session.showingPlayer)
        #expect(session.embeddedURL == nil)
        #expect(session.error != nil)
        #expect(session.failedOptionIDs == [option.id])
        #expect(history.entries.isEmpty)
        session.closePlayer()
        #expect(!session.showingPlayer)
        #expect(session.embeddedURL == nil)
    }
}


@MainActor
struct PlaybackFallbackTests {
    @Test func resolvedQualitiesSwitchStreamsAndRestoreAcrossSessions() async throws {
        let suite = "Smotri.resolvedQuality.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let high = try #require(URL(string: "https://example.test/720.m3u8"))
        let low = try #require(URL(string: "https://example.test/360.m3u8"))
        let option = PlaybackOption(id: "kodik", source: "AnimeGo", label: "AniDUB", location: .direct(high),
                                    upstreamPlayer: "Kodik")
        let episode = CatalogEpisode(id: "episode", number: 1, options: [option])
        let media = ResolvedNativeMedia(url: high, markers: nil, streamsByQuality: [720: high, 360: low])
        let provider = QualityPlaybackProvider(episode: episode, media: media)
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        var played: [URL] = []
        func makeSession() -> PlaybackSession {
            PlaybackSession(source: .animeGo(title), provider: provider, history: WatchHistory(defaults: nil),
                            voiceDefaults: defaults, prepare: { url, _, _, _ in played.append(url) })
        }

        let session = makeSession()
        await session.load()
        await session.open(episode)
        defer { session.stop() }
        #expect(session.mediaQualities.map(\.height) == [720, 360])
        let choice = try #require(session.mediaQualities.last)
        await session.selectMediaQuality(choice)
        #expect(played == [high, low])
        #expect(session.selectedMediaQuality == choice)

        let reopened = makeSession()
        await reopened.load()
        await reopened.open(episode)
        defer { reopened.stop() }
        #expect(reopened.selectedMediaQuality == choice)
        #expect(played == [high, low, low])
    }

    @Test func selectedPlayerAndQualityAreRestoredForTheSameStudio() async throws {
        let suite = "Smotri.qualityPreference.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = try #require(URL(string: "https://example.test/stream.m3u8"))
        let high = PlaybackOption(id: "high", source: "AnimeGo", label: "AniDUB", location: .direct(url),
                                  upstreamPlayer: "AniBoom", quality: 1080)
        let low = PlaybackOption(id: "low", source: "AnimeGo", label: "AniDUB", location: .direct(url),
                                 upstreamPlayer: "Kodik", quality: 480)
        let one = CatalogEpisode(id: "one", number: 1, options: [high, low])
        let two = CatalogEpisode(id: "two", number: 2, options: [high, low])
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        let session = PlaybackSession(source: .animeGo(title), provider: TestPlaybackProvider(episode: one),
                                      history: WatchHistory(defaults: nil), voiceDefaults: defaults, prepare: { _, _, _, _ in })
        await session.load()
        await session.open(one)
        #expect(session.selectedOption == high)
        await session.select(low, exact: true)
        #expect(session.selectedOption == low)
        session.stop()

        let reopened = PlaybackSession(source: .animeGo(title), provider: TestPlaybackProvider(episode: two),
                                       history: WatchHistory(defaults: nil), voiceDefaults: defaults, prepare: { _, _, _, _ in })
        await reopened.load()
        await reopened.open(two)
        #expect(reopened.selectedOption == low)
        reopened.stop()
    }

    @Test func manualStudioPreferenceSurvivesEpisodeAndSessionChange() async throws {
        let suite = "Smotri.voicePreference.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PlaybackOption(id: "first", source: "AnimeGo", label: "AniDUB", location: .direct(URL(string: "https://example.test/first")!))
        let desired = PlaybackOption(id: "desired", source: "YummyAnime", label: "SHIZA Project", location: .direct(URL(string: "https://example.test/desired")!))
        let next = PlaybackOption(id: "next", source: "AnimeGo", label: "SHIZA Project", location: .direct(URL(string: "https://example.test/next")!))
        let one = CatalogEpisode(id: "episode1", number: 1, options: [first, desired])
        let two = CatalogEpisode(id: "episode2", number: 2, options: [first, next])
        let release = Release(id: 42, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        let session = PlaybackSession(source: .aniLiberty(release), provider: TestPlaybackProvider(episode: one), history: WatchHistory(defaults: nil), voiceDefaults: defaults, prepare: { _, _, _, _ in })
        await session.load()
        await session.open(one)
        await session.select(desired)
        #expect(session.selectedOption == desired)
        session.closePlayer()
        let reopened = PlaybackSession(source: .aniLiberty(release), provider: TestPlaybackProvider(episode: two), history: WatchHistory(defaults: nil), voiceDefaults: defaults, prepare: { _, _, _, _ in })
        await reopened.load()
        await reopened.open(two)
        #expect(reopened.selectedOption == next)
        reopened.closePlayer()
    }

    @Test func mergedAniLibriaGroupSurvivesEitherProviderFailure() async throws {
        let liberty = PlaybackOption(id: "aniliberty:1", source: "AniLiberty", label: "720p",
            location: .direct(URL(string: "https://example.test/liberty.m3u8")!))
        let go = PlaybackOption(id: "animego:1", source: "AnimeGo", label: "AniLibria",
            location: .direct(URL(string: "https://example.test/animego.m3u8")!))
        let other = PlaybackOption(id: "yummy:1", source: "YummyAnime", label: "Other",
            location: .direct(URL(string: "https://example.test/other.m3u8")!))
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        let title = AnimeGoTitle(path: "/anime/sample-42", title: "Test", english: nil, year: nil, posterURL: nil)
        let episode = CatalogEpisode(id: "episode", number: 1, options: [liberty, go, other])
        for (bad, good, source) in [(liberty, go, CatalogPlaybackSource.aniLiberty(release)), (go, liberty, CatalogPlaybackSource.animeGo(title))] {
            var attempted: [URL] = []
            let session = PlaybackSession(source: source, provider: TestPlaybackProvider(episode: episode),
                history: WatchHistory(defaults: nil), prepare: { url, _, _, _ in
                    attempted.append(url)
                    if url.lastPathComponent == (bad.providerID == .aniLiberty ? "liberty.m3u8" : "animego.m3u8") {
                        throw URLError(.timedOut)
                    }
                })
            await session.load()
            await session.open(episode)
            #expect(session.selectedOption == good)
            #expect(session.error == nil)
            #expect(session.failedOptionIDs == [bad.id])
            #expect(session.verifiedOptionIDs == [good.id])
            #expect(!attempted.contains { $0.lastPathComponent == "other.m3u8" })
            let group = try #require(session.voiceGroups.first { $0.id == good.voiceKey })
            #expect(group.variants.count == 2)
            #expect(session.isVoiceAvailable(group))
            #expect(session.preferredOption(for: group) == good)
            #expect(session.visibleVoiceGroups.contains { $0.id == group.id })
            session.closePlayer()
        }
    }

    @Test func fallsBackToWorkingQualityAndMarksFailedOption() async throws {
        let bad = PlaybackOption(id: "aniliberty:bad", source: "AniLiberty", label: "1080p", location: .direct(URL(string: "https://example.test/bad")!))
        let good = PlaybackOption(id: "aniliberty:good", source: "AniLiberty", label: "720p", location: .direct(URL(string: "https://example.test/good")!))
        let episode = CatalogEpisode(id: "episode", number: 1, options: [bad, good])
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        let session = PlaybackSession(source: .aniLiberty(release), provider: TestPlaybackProvider(episode: episode),
                                      history: WatchHistory(defaults: nil), prepare: { url, _, _, _ in
            if url.lastPathComponent == "bad" { throw URLError(.resourceUnavailable) }
        })
        await session.load()
        await session.open(episode)
        #expect(session.selectedOption == good)
        #expect(session.failedOptionIDs == [bad.id])
        #expect(session.verifiedOptionIDs == [good.id])
        #expect(session.error == nil)
        #expect(session.playbackNotice != nil)
        let group = try #require(session.voiceGroups.first)
        #expect(session.voiceFailureDetail(for: group)?.contains("AVPlayer:") == true)
        #expect(session.voiceFailureReport.contains("AniLiberty"))
        session.closePlayer()
    }
}


@MainActor
private final class RefreshingPlaybackProvider: PlaybackProviding {
    private let stale: CatalogEpisode
    private let fresh: CatalogEpisode
    private var loads = 0
    private(set) var invalidations = 0
    func invalidateCache() { invalidations += 1 }

    init(stale: CatalogEpisode, fresh: CatalogEpisode) {
        self.stale = stale
        self.fresh = fresh
    }
    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode] {
        loads += 1
        return [loads == 1 ? stale : fresh]
    }
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] { episode.options }
    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation { option.location }
}

@MainActor
struct PlaybackRetryTests {
    @Test func targetedRetryKeepsRequestedStudio() async throws {
        let good = PlaybackOption(id: "good", source: "AnimeGo", label: "Other", location: .direct(URL(string: "https://example.test/good")!))
        let bad = PlaybackOption(id: "bad", source: "YummyAnime", label: "SHIZA Project", location: .direct(URL(string: "https://example.test/expired")!))
        let fresh = PlaybackOption(id: "fresh", source: "YummyAnime", label: "SHIZA Project", location: .direct(URL(string: "https://example.test/current")!))
        let first = CatalogEpisode(id: "episode", number: 1, options: [good, bad])
        let updated = CatalogEpisode(id: first.id, number: 1, options: [good, fresh])
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        var attempted: [URL] = []
        let session = PlaybackSession(source: .aniLiberty(release),
                                      provider: RefreshingPlaybackProvider(stale: first, fresh: updated),
                                      history: WatchHistory(defaults: nil), prepare: { url, _, _, _ in
            attempted.append(url)
            if url.lastPathComponent == "expired" { throw URLError(.timedOut) }
        })
        await session.load()
        await session.open(first)
        #expect(session.selectedOption == good)
        await session.select(bad)
        #expect(session.failedOptionIDs.contains(bad.id))
        await session.retryUnavailable(voiceKey: bad.voiceKey)
        #expect(session.selectedOption == fresh)
        #expect(attempted.map(\.lastPathComponent) == ["good", "expired", "current"])
        session.closePlayer()
    }

    @Test func refreshReplacesExpiredLinkAndClearsFailure() async throws {
        let staleURL = try #require(URL(string: "https://example.test/expired"))
        let freshURL = try #require(URL(string: "https://example.test/current"))
        let stale = PlaybackOption(id: "aniliberty:1", source: "AniLiberty", label: "720p", location: .direct(staleURL))
        let fresh = PlaybackOption(id: stale.id, source: stale.source, label: stale.label, location: .direct(freshURL))
        let first = CatalogEpisode(id: "episode", number: 1, options: [stale])
        let updated = CatalogEpisode(id: first.id, number: 1, options: [fresh])
        let release = Release(id: 1, shikimori: nil, name: .init(main: "Test", english: nil), year: nil, poster: nil, description: nil, episodes: nil)
        var attempted: [URL] = []
        let provider = RefreshingPlaybackProvider(stale: first, fresh: updated)
        let session = PlaybackSession(source: .aniLiberty(release),
                                      provider: provider,
                                      history: WatchHistory(defaults: nil), prepare: { url, _, _, _ in
            attempted.append(url)
            if url == staleURL { throw NSError(domain: NSURLErrorDomain, code: -1001, userInfo: [NSLocalizedDescriptionKey: "private token"]) }
        })
        await session.load()
        await session.open(first)
        #expect(session.failedOptionIDs == [stale.id])
        #expect(session.error?.contains("-1001") == true)
        #expect(session.error?.contains("private token") == false)
        await session.retryUnavailable()
        #expect(provider.invalidations == 1)
        #expect(attempted == [staleURL, freshURL])
        #expect(session.selectedOption == fresh)
        #expect(session.error == nil)
        #expect(session.failedOptionIDs.isEmpty)
        #expect(session.optionFailures.isEmpty)
        session.closePlayer()
    }
}

@MainActor
struct ViewingPreferenceTests {
    @Test func prioritiesFallThroughAndRespectManualSelection() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["Нет в списке", "AniDUB", "AniStar"], forKey: PlaybackPriorities.voicesKey)
        defaults.set(["Kodik", "AniBoom", "CVH"], forKey: PlaybackPriorities.playersKey)
        let options = [("AniStar", "Kodik"), ("AniDUB", "CVH"), ("AniDUB", "AniBoom"), ("AniDUB", "Kodik")].map { voice, player in
            let id = voice + player
            return PlaybackOption(id: id, source: "AnimeGo", label: voice,
                                  location: .direct(URL(string: "https://example.test/" + id)!),
                                  upstreamPlayer: player, provider: .animeGo, studio: voice)
        }
        let episode = CatalogEpisode(id: "one", number: 1, options: options)
        let provider = HistoryLaunchProvider(episodes: [episode])
        let source = AnimeGoTitle(path: "/anime/test-27", title: "Test", english: nil, year: nil, posterURL: nil)
        var tried = [String]()
        let session = PlaybackSession(source: .animeGo(source), provider: provider, history: WatchHistory(defaults: nil),
                                      voiceDefaults: defaults, prepare: { url, _, _, _ in
            tried.append(url.lastPathComponent)
            if tried.count == 1 { throw URLError(.cannotConnectToHost) }
        })
        defer { session.stop() }
        await session.load()
        await session.open(episode)
        #expect(tried == ["AniDUBKodik", "AniDUBAniBoom"])
        #expect(session.selectedOption?.playerName == "AniBoom")
        await session.select(options[0], exact: true)
        #expect(session.selectedOption?.studio == "AniStar")
    }

    @Test func automaticSeasonsOnlyFollowUnambiguousTVSequels() throws {
        let json = """
        {"franchise_releases":[
          {"sort_order":1,"release":{"id":1,"name":{"main":"Тайтл"},"year":2024,"type":{"value":"TV"}}},
          {"sort_order":3,"release":{"id":3,"name":{"main":"Тайтл 2"},"year":2025,"type":{"value":"TV"}}},
          {"sort_order":2,"release":{"id":2,"name":{"main":"Тайтл 2"},"year":2024,"type":{"value":"OVA"}}},
          {"sort_order":4,"release":{"id":4,"name":{"main":"Тайтл 3"},"year":2026,"type":{"value":"TV"}}},
          {"sort_order":5,"release":{"id":5,"name":{"main":"Тайтл Мини 4"},"year":2027,"type":{"value":"TV"}}}]}
        """
        let franchise = try JSONDecoder().decode(Franchise.self, from: Data(json.utf8))
        var first = try #require(franchise.franchiseReleases?.first?.release)
        let seasons = SeasonContinuation.numbered(after: first, franchises: [franchise])
        #expect(seasons.map(\.title) == ["Тайтл 2", "Тайтл 3"])
        #expect(seasons.map(\.automatic) == [true, false])
        first.isOngoing = true
        #expect(SeasonContinuation.numbered(after: first, franchises: [franchise]).isEmpty)
        let relations = try JSONDecoder().decode([ShikimoriRelated].self, from: Data("""
        [{"relation":"Sequel","anime":{"id":2,"name":"special","kind":"special"}},
         {"relation":"Side story","anime":{"id":3,"name":"side","kind":"tv"}},
         {"relation":"Sequel","anime":{"id":4,"name":"next","kind":"tv"}},
         {"relation":"Sequel","anime":{"id":5,"name":"announced","kind":"tv","status":"anons"}}]
        """.utf8))
        #expect(SeasonContinuation.directSequels(relations, excluding: 1).map(\.id) == [4])
    }

    @Test func exhaustedRecoveryResetsOnPauseOrMovingPosition() {
        var monitor = StallMonitor()
        for second in [0, 6, 18, 42, 48] { _ = monitor.recover(position: 8, now: Double(second), active: true) }
        #expect(monitor.exhausted)
        let paused = monitor.recover(position: 8, now: 49, active: false)
        #expect(!paused)
        #expect(!monitor.exhausted && monitor.retries == 0)
        let moved = monitor.recover(position: 9, now: 99, active: true)
        #expect(!moved)
    }
}

@MainActor
struct AnnouncementTests {
    @Test func nominalFirstEpisodeIsNotPlayableAndARealSourceWins() async throws {
        let title = AnimeGoTitle(path: "/anime/test-449", title: "Test", english: nil, year: 2027, posterURL: nil)
        let nominal = try await CatalogPlaybackAPI.animeGoEpisodes(for: title, fetchEpisodes: { [1] }, fetchFirstVoices: { [] })
        let placeholder = try #require(nominal.first)
        let session = PlaybackSession(source: .animeGo(title), provider: HistoryLaunchProvider(episodes: nominal),
                                      history: WatchHistory(defaults: nil))
        await session.load()
        #expect(session.isAnnouncement)
        #expect(session.displayedEpisodes.isEmpty && session.playableEpisodes.isEmpty)
        await session.open(placeholder)
        #expect(!session.showingPlayer)
        let real = CatalogEpisode(id: "first", number: 1, options: [
            PlaybackOption(id: "yummy:1", source: "YummyAnime", label: "Test", location: .direct(URL(string: "https://example.test/1")!))
        ])
        let merged = mergeCatalogEpisodes(primary: nominal, additional: [real])
        #expect(merged.first?.placeholder == false && merged.first?.options.count == 1)
    }

    @Test func premiereDateIsSeparateFromEpisodes() async throws {
        let data = Data(#"{"id":999,"name":"Test","status":"anons","aired_on":"2030-01-17","episodes_aired":0}"#.utf8)
        let schedule = try JSONDecoder().decode(ReleaseSchedule.self, from: data)
        let title = AnimeGoTitle(path: "/anime/test-999", title: "Test", english: nil, year: 2030, posterURL: nil)
        let session = PlaybackSession(source: .animeGo(title), history: WatchHistory(defaults: nil))
        await session.loadReleaseSchedule(knownID: 999, fetch: { schedule })
        #expect(session.isAnnouncement && session.displayedEpisodes.isEmpty)
        #expect(session.premiere == "17 января 2030")
        #expect(AnnouncementIndex.calendarDate("2030-01") == nil)
    }
}
