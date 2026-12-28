import Foundation
import Testing
@testable import Smotri

@MainActor
struct SeasonContinuationTests {
    private func release(_ id: Int, _ title: String, kind: String = "TV", ongoing: Bool = false) -> Release {
        Release(id: id, shikimori: .init(id: 100 + id), name: .init(main: title, english: nil), year: 2025,
                poster: nil, description: nil, episodes: nil, type: .init(value: kind, description: nil),
                isOngoing: ongoing)
    }

    private func sequels(_ releases: [Release], index: Int = 0) -> [SeasonContinuation] {
        let entries = releases.enumerated().map { Franchise.Entry(release: $0.element, sortOrder: $0.offset + 1) }
        return SeasonContinuation.numbered(after: releases[index], franchises: [.init(franchiseReleases: entries.reversed())])
    }

    @Test func alternateDubsKeepSeasonOrderAndPlayTheMatchingEdition() {
        let a = release(406, "Код Гиасс: Восставший Лелуш R1")
        let b = release(407, "Код Гиасс: Восстание Лелуша R2")
        func dub(_ id: Int, _ original: Release) -> Release {
            Release(id: id, shikimori: original.shikimori, name: .init(main: original.name.main + " — новый дубляж", english: nil),
                    year: original.year, poster: nil, description: nil, episodes: nil, type: original.type)
        }
        let otherA = dub(9782, a), otherB = dub(10151, b)
        let all = [a, b, otherA, otherB]
        let entries = all.enumerated().map { Franchise.Entry(release: $0.element, sortOrder: $0.offset + 1) }
        let directory = SeasonContinuation.directory(current: otherA, franchises: [.init(franchiseReleases: entries.reversed())])
        #expect(directory.map(\.title) == [otherA.name.main, otherB.name.main])
        #expect(directory.map(\.automatic) == [false, true])
        #expect(sequels(all).first?.title == b.name.main)
    }

    @Test func splitCourBeforeNumberedSequel() {
        let first = release(9886, "Дни Сакамото")
        let part = release(9969, "Дни Сакамото. Часть 2")
        var season = release(10370, "Дни Сакамото 2")
        season.createdAt = "2026-11-15T12:25:46+00:00"
        #expect(season.isAnnouncement)
        #expect(sequels([first, part, season]).map(\.title) == [part.name.main])
        #expect(sequels([first, part, season], index: 1).isEmpty)
        season.freshAt = "2027-01-18T10:00:00+00:00"
        #expect(!season.isAnnouncement)
        let chain = sequels([first, part, season])
        #expect(chain.map(\.title) == [part.name.main, season.name.main])
        #expect(chain.map(\.automatic) == [true, false])
        #expect(sequels([first, part, season], index: 1).first?.automatic == true)
    }

    @Test func secondSeasonAlsoHasItsOwnParts() {
        let first = release(9670, "Операция: Семейка Ёдзакура")
        let second = release(10164, "Операция: Семейка Ёдзакура 2")
        let part = release(10318, "Операция: Семейка Ёдзакура 2. Часть 2", ongoing: true)
        let future = release(4, "Операция: Семейка Ёдзакура 3")
        let titles = [first, second, part, future]
        #expect(sequels(titles).map(\.title) == [second.name.main, part.name.main])
        let afterSecond = sequels(titles, index: 1)
        #expect(afterSecond.map(\.title) == [part.name.main])
        #expect(afterSecond.first?.automatic == true)
        #expect(sequels(titles, index: 2).isEmpty)
    }

    @Test func unavailableOrAmbiguousPartCannotBeSkipped() {
        let first = release(1, "Тестовый тайтл")
        let part = release(2, "Тестовый тайтл. Часть 2")
        let duplicate = release(3, "Тестовый тайтл, 2-я часть")
        let third = release(4, "Тестовый тайтл. Часть 3")
        let next = release(5, "Тестовый тайтл 2")
        #expect(sequels([first, part, duplicate, next]).isEmpty)
        #expect(sequels([first, third, next]).isEmpty)
        var blocked = part
        blocked.isBlockedByGeo = true
        #expect(sequels([first, blocked, next]).isEmpty)
        #expect(sequels([first, release(6, "Тестовый тайтл. Часть 2", kind: "OVA"), next]).map(\.title) == [next.name.main])
        #expect(sequels([first, release(7, "Тестовый тайтл. Спин-офф 2")]).isEmpty)
    }

    @Test func onlyExactPartBoundaryPermitsContinuousEpisodeNumbers() throws {
        let first = release(1, "Series 2nd Season")
        let following = release(2, "Series Season 2 Part 2")
        let season = release(3, "Series Season 3")
        let choices = sequels([first, following, season])
        let part = try #require(choices.first)
        let next = try #require(choices.last)
        #expect(choices.count == 2)
        let before = CatalogTitleMetadata(first)
        let twelve = CatalogEpisode(id: "e12", number: 12, options: [], listedProviders: [.animeGo])
        let one = CatalogEpisode(id: "e1", number: 1, options: [], listedProviders: [.animeGo])
        let empty = CatalogEpisode(id: "e1", number: 1, options: [], placeholder: true)
        #expect(part.firstEpisode(in: [twelve], after: before, finalNumber: 11) == twelve)
        #expect(part.firstEpisode(in: [twelve], after: before, finalNumber: 10) == nil)
        #expect(next.firstEpisode(in: [twelve], after: before, finalNumber: 11) == nil)
        #expect(part.firstEpisode(in: [empty], after: before, finalNumber: 11) == nil)
        #expect(part.firstEpisode(in: [twelve, one], after: before, finalNumber: 11) == one)
    }
}

extension SeasonContinuationTests {
    @Test func directoryIncludesPriorCurrentAndFollowingPartsInFranchiseOrder() throws {
        let series = [release(1, "Тест"), release(2, "Тест 2"), release(3, "Тест 2. Часть 2")]
        let entries = series.enumerated().map { Franchise.Entry(release: $0.element, sortOrder: $0.offset + 1) }
        let source = Franchise(franchiseReleases: entries.reversed())
        for (index, current) in series.enumerated() {
            let rows = SeasonContinuation.directory(current: current, franchises: [source, source])
            #expect(rows.map(\.title) == series.map(\.name.main))
            #expect(rows.filter(\.isCurrent).map(\.title) == [current.name.main])
            #expect(rows.compactMap { $0.subtitle(in: rows) } == ["Сезон 1", "Сезон 2 · Часть 1", "Сезон 2 · Часть 2"])
            #expect(rows.filter(\.automatic).map(\.title) == Array(series.dropFirst(index + 1).prefix(1)).map(\.name.main))
        }
    }

    @Test func combinesGoPrequelAndSequelWithoutDuplicatingOrGoingBack() throws {
        let anime = release(2, "Тестовый сериал 2")
        let html = """
        <div class="seasons-item g-col-12">
        <a class="seasons__link text-line-clamp" href="/anime/test-11">Тестовый сериал</a>
        <div class="seasons__info small"><span>Сериал</span><span>2024</span><div>Предыстория</div></div></div>
        <div class="seasons-item g-col-12 d-none">
        <a class="seasons__link text-line-clamp" href="/anime/test-13">Тестовый сериал 2. Часть 2</a>
        <div class="seasons__info small"><span>Сериал</span><span>2025</span><div>Продолжение</div></div></div>
        <div class="seasons-item g-col-12">
        <a class="seasons__link text-line-clamp" href="/anime/test-14">Тестовый сериал 3</a>
        <div class="seasons__info small"><span>Фильм</span><span>2025</span><div>Продолжение</div></div></div>
        """
        let links = AnimeGoSearch.parseSeasons(html)
        #expect(links.map(\.previous) == [true, false])
        let first = SeasonContinuation.addingAnimeGo(links, to: [], current: .aniLiberty(anime))
        let rows = SeasonContinuation.addingAnimeGo(links, to: first, current: .aniLiberty(anime))
        #expect(rows.map(\.title) == ["Тестовый сериал", "Тестовый сериал 2", "Тестовый сериал 2. Часть 2"])
        #expect(rows.filter(\.automatic).map(\.title) == ["Тестовый сериал 2. Часть 2"])
        #expect(rows.filter(\.isCurrent).map(\.title) == [anime.name.main])
    }

    @Test func confirmedFirstEpisodeScheduleOverridesCatalogDateForExactSeasonOnly() {
        let index = AnnouncementIndex()
        let title = AnimeGoTitle(path: "/anime/test-112", title: "Тестовый сериал 2", english: nil, year: 2025, posterURL: nil)
        let matching = SearchSuggestion.liberty(release(2, title.title))
        let other = SearchSuggestion.liberty(release(3, "Тестовый сериал 2. Часть 2"))
        let html = """
        <div>Анонс</div><script>{"datePublished":"2025-01-19"}</script>
        <div class="schedule-episodes-table__tbody py-2">
        <div data-number="1"></div><span class="text-truncate"><span>18 января 2025</span></span>
        <div data-number="2"></div><span class="text-truncate"><span>25 января 2025</span></span>
        </div>
        """
        index.inspect(html, for: title)
        index.transferPremiere(from: title, to: matching)
        index.transferPremiere(from: title, to: other)
        #expect(index.date(for: matching) == "18 января 2025")
        #expect(index.broadcast(for: matching) == "18 января 2025")
        #expect(index.date(for: other) == nil)
        #expect(AnnouncementIndex.firstBroadcast(in: html.replacingOccurrences(of: "18 января 2025", with: "")) == nil)
    }
}

extension SeasonContinuationTests {
    @Test func viewingOrderKeepsSplitSeasonsAndAnnouncedFilmsManual() throws {
        func title(_ id: Int, _ name: String, kind: String = "tv", announced: Bool = false) throws -> YummyTitle {
            let json = """
            {"anime_id":\(id),"anime_url":"test-\(id)","title":"\(name)","year":2025,
             "type":{"alias":"\(kind)"},"anime_status":{"alias":"\(announced ? "announcement" : "released")"}}
            """
            return try JSONDecoder().decode(YummyTitle.self, from: Data(json.utf8))
        }
        let name = "Монолог фармацевта"
        let current = CatalogPlaybackSource.aniLiberty(release(1, name))
        let rows = [SeasonContinuation(source: current, automatic: false, isCurrent: true),
                    SeasonContinuation(source: .aniLiberty(release(2, name + " 2")), automatic: true)]
        let order = try [title(10, name), title(20, name + " 2"), title(30, name + " 3"),
                         title(31, name + " 3 | Часть 2", announced: true)]
        let result = SeasonContinuation.addingViewingOrder(order, anchor: 10, current: current, to: rows)
        #expect(result.map(\.title) == order.map(\.title))
        #expect(result.filter(\.automatic).map(\.id) == [rows[1].id])
        #expect(result.last?.subtitle(in: result) == "Сезон 3 · Часть 2")
        let shadow = "Восхождение в тени!"
        let titles = try [title(1, shadow), title(2, shadow + " 2"),
                          title(3, shadow + " Реверберация", kind: "movie", announced: true)]
        let links = SeasonContinuation.addingViewingOrder(titles, anchor: 1, current: .yummy(titles[0]), to: [])
        #expect(links.count == 3)
        #expect(links.last?.isSeries == false)
        #expect(links.last?.available == false)
        #expect(links.filter(\.automatic).isEmpty)
    }
}

extension SeasonContinuationTests {
    @Test func announcedONAIsLinkedOnceAcrossCatalogs() throws {
        let html = """
        <div class="seasons-item g-col-12">
        <a class="seasons__link" href="/anime/povelitel-tain-bezlikii-4802">Повелитель тайн: Безликий</a>
        <div class="seasons__info"><span>ONA</span><span>2027</span><div>Продолжение</div></div></div>
        """
        let data = """
        [{"anime_id":11092,"anime_url":"clown","title":"Повелитель тайн: Клоун","year":2025,"type":{"alias":"ona"}},
         {"anime_id":27009,"anime_url":"faceless","title":"Повелитель тайн: Безликий","year":2027,
          "type":{"alias":"ona"},"anime_status":{"alias":"announcement"}}]
        """
        let order = try JSONDecoder().decode([YummyTitle].self, from: Data(data.utf8))
        let current = CatalogPlaybackSource.yummy(order[0])
        let links = AnimeGoSearch.parseSeasons(html)
        #expect(links.first?.isONA == true)
        let rows = SeasonContinuation.addingAnimeGo(links, to: [], current: current)
        for initial in [rows, []] {
            let result = SeasonContinuation.addingViewingOrder(order, anchor: 11092, current: current, to: initial)
            #expect(result.map(\.title) == order.map(\.title))
            #expect(result.last?.automatic == false)
        }
    }
}

extension SeasonContinuationTests {
    @Test func namedSeasonsCountOncePerArcAndSkipMovies() {
        let releases = [release(1, "Доктор Стоун"), release(2, "Доктор Стоун: Каменные войны"),
                        release(3, "Доктор Стоун: Рюсуй", kind: "MOVIE"),
                        release(4, "Доктор Стоун: Новый мир"), release(5, "Доктор Стоун: Новый мир | Часть 2"),
                        release(6, "Доктор Стоун: Научное будущее"), release(7, "Доктор Стоун: Научное будущее. Часть 2")]
        let rows = releases.map { SeasonContinuation(source: .aniLiberty($0), automatic: false) }
        #expect(rows.map { $0.subtitle(in: rows) } == ["Сезон 1", "Сезон 2", "2025", "Сезон 3 · Часть 1",
                                                      "Сезон 3 · Часть 2", "Сезон 4 · Часть 1", "Сезон 4 · Часть 2"])
        #expect(rows[4].cardTitle == "Доктор Стоун: Новый мир")
    }

    @Test func numberedAndNamedSeasonShareExternalID() throws {
        let data = """
        [{"anime_id":1,"anime_url":"school","title":"Школа магии","year":2025},
         {"anime_id":2,"anime_url":"guest","title":"Школа магии 2","year":2025,"remote_ids":{"shikimori_id":102}}]
        """
        let order = try JSONDecoder().decode([YummyTitle].self, from: Data(data.utf8))
        let current = CatalogPlaybackSource.aniLiberty(release(1, "Школа магии"))
        let rows = [SeasonContinuation(source: current, automatic: false, isCurrent: true),
                    SeasonContinuation(source: .aniLiberty(release(2, "Школа магии: Гость")), automatic: true)]
        let result = SeasonContinuation.addingViewingOrder(order, anchor: 1, current: current, to: rows)
        #expect(result.map(\.id) == rows.map(\.id))
        #expect(result.last?.automatic == true)
    }
}
