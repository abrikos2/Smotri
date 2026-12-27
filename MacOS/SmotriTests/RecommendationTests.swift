import Foundation
import Testing
@testable import Smotri

@MainActor
struct RecommendationTests {
    private func liberty(_ id: Int, year: Int = 2024, shiki: Int? = nil) -> SearchSuggestion {
        .liberty(Release(id: id, shikimori: shiki.map { .init(id: $0) }, name: .init(main: "Синий мир", english: "Blue world"),
                         year: year, poster: nil, description: nil, episodes: nil))
    }

    private func go(_ path: String, _ title: String, year: Int = 2024) -> SearchSuggestion {
        .animeGo(AnimeGoTitle(path: "/anime/" + path, title: title, english: nil, year: year, posterURL: nil))
    }

    private func yummy(_ id: Int, _ title: String, shiki: Int? = nil) -> SearchSuggestion {
        .yummy(YummyTitle(id: id, alias: "test-\(id)", title: title, originalTitle: nil, otherTitles: nil,
                          japanese: nil, year: 2024, description: nil, poster: nil, remoteIDs: shiki.map { .init(shikimoriID: $0) }))
    }

    @Test func emptyHistoryUsesRatingAndTiesFollowFirstOccurrence() async throws {
        let genres = try await Recommendations.preferences([])
        #expect(genres.isEmpty)
        #expect(CatalogFilter(popular: true).query(page: 1).first { $0.name == "f[sorting]" }?.value == "RATING_DESC")
        #expect(Recommendations.mostFrequentGenres(in: [
            ["Спорт", "Драма", "Драма"], ["Спорт", "Комедия"], ["Музыка", "Комедия"], ["Музыка"]
        ]) == ["Спорт", "Комедия", "Музыка"])
    }

    @Test func oneSeriesAcrossProvidersAndPagesEvenIfSequelArrivesFirst() {
        let first = liberty(1, shiki: 123)
        let secondSeason = go("second-55", "Синий мир", year: 2025)
        let sameID = yummy(10, "Blue", shiki: 123)
        let conflicting = yummy(11, "Синий мир", shiki: 124)
        let otherYear = liberty(2, year: 2025, shiki: 222)
        let fresh = RecommendationCatalog.distinct(
            [sameID, first, secondSeason, go("renamed-55", "Новое название"), conflicting, otherYear],
            after: [], excluding: first)
        #expect(fresh.map(\.id) == [go("renamed-55", "Новое название").id])
        let repeated = RecommendationCatalog.distinct(fresh, after: fresh, excluding: first)
        #expect(repeated.isEmpty)
    }

    @Test func onlyFirstSeasonsForBothShelves() {
        let first = go("sakamoto-3", "Дни Сакамото")
        let second = yummy(1, "Дни Сакамото. Часть 2")
        let series = RecommendationSeries([.init(name: "Дни Сакамото", english: "Sakamoto Days", year: 2024)])
        let rows = RecommendationCatalog.distinct([
            second, go("sakamoto-2", "Дни Сакамото 2"), first, yummy(2, "Sakamoto Days"),
            go("other-4", "Дни Сакамото: Возвращение", year: 2025),
            yummy(4, "Операция: Семейка Ёдзакура 2. Часть 1"), yummy(5, "Синий мир [ТВ-2]"),
            yummy(6, "Blue world 2nd Season"), yummy(7, "Код Гиасс R2 — новый дубляж"),
            yummy(8, "Синий мир II"), yummy(9, "Мир: Вторая часть"), yummy(10, "Кайдзю № 8"),
            yummy(11, "Моб Психо 100"), yummy(12, "86"), yummy(13, "Синий мир. Сезон 1"),
            yummy(14, "Инициал Ди: Стадия вторая"), yummy(15, "Initial D Fifth Stage"),
            yummy(16, "Инициал Ди: Финальная стадия"), yummy(17, "Инициал Ди: Стадия первая"),
            yummy(18, "Дорога 2: Возвращение")
        ], after: [], excluding: nil, series: series)
        #expect(rows.map(\.metadata.title) == ["Дни Сакамото", "Кайдзю № 8", "Моб Психо 100", "86", "Синий мир. Сезон 1", "Инициал Ди: Стадия первая"])
        #expect(RecommendationCatalog.distinct([first], after: [], excluding: second, series: series).isEmpty)
        #expect(RecommendationCatalog.distinct([yummy(14, "Sakamoto Days")], after: rows, excluding: nil, series: series).isEmpty)
    }

    @Test func automaticPaginationSkipsSequelOnlyAndDuplicatePages() async {
        let model = RecommendationResults()
        let request = RecommendationResults.Request(sourceID: nil, history: [], revision: 0)
        let catalog = RecommendationCatalog()
        var pages = [Int]()
        func load() async {
            await model.load(request, source: nil, history: [], catalog: catalog, directory: .init()) { key in
                guard key.provider == .animeGo else { return .init(titles: [], more: false) }
                pages.append(key.page)
                let title = ["Весна 2", "Весна", "Весна", "Зима"][key.page - 1]
                return .init(titles: [go("page-\(key.page)", title)], more: key.page < 4)
            }
        }
        await load()
        #expect(pages == [1, 2])
        model.advance()
        model.advance()
        await load()
        model.advance()
        await load()
        #expect(pages == [1, 2, 3, 4])
        #expect(model.results.map(\.metadata.title) == ["Весна", "Зима"])
    }

    @Test func allProvidersInterleaveCacheAndSurviveOneFailure() async {
        let catalog = RecommendationCatalog()
        let providers: [PlaybackProviderID] = [.aniLiberty, .animeGo, .yummy]
        var requests: [PlaybackProviderID: Int] = [:]
        let fetch: @MainActor (RecommendationCatalog.Key) async throws -> RecommendationCatalog.Page = { key in
            requests[key.provider, default: 0] += 1
            if key.page == 2 && key.provider == .animeGo { throw URLError(.timedOut) }
            let item: SearchSuggestion
            switch key.provider {
            case .aniLiberty: item = liberty(key.page)
            case .animeGo: item = go("example-23", "Оранжевый дом")
            default: item = yummy(key.page, "Летний день")
            }
            return .init(titles: [item], more: key.page == 1)
        }
        let one = await catalog.load(names: [], page: 1, providers: providers, fetch: fetch)
        #expect(one.titles.map(\.provider) == providers)
        #expect(one.remaining == providers)
        #expect(one.failed.isEmpty)
        _ = await catalog.load(names: [], page: 1, providers: providers, fetch: fetch)
        #expect(providers.allSatisfy { requests[$0] == 1 })
        let two = await catalog.load(names: [], page: 2, providers: providers, fetch: fetch)
        #expect(two.titles.map(\.provider) == [.aniLiberty, .yummy])
        #expect(two.failed == [.animeGo])
        #expect(two.remaining.isEmpty)
        catalog.clear()
        _ = await catalog.load(names: [], page: 1, providers: providers, fetch: fetch)
        #expect(providers.allSatisfy { requests[$0] == 3 })
    }

    @Test func duplicateProviderIDsKeepTheLatestEpisode() {
        let title = go("example-1", "Зимний пейзаж")
        let rows = FeedTitle.interleaved([[FeedTitle(title, episode: 2), FeedTitle(title, episode: 4)]])
        #expect(rows.count == 1)
        #expect(rows.first?.episode == 4)
    }
}
