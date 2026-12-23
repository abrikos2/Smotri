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

    @Test func preservesSeasonsAndDistinctIdentifiersAcrossPages() {
        let first = liberty(1, shiki: 123)
        let secondSeason = go("second-55", "Синий мир", year: 2025)
        let sameID = yummy(10, "Blue", shiki: 123)
        let conflicting = yummy(11, "Синий мир", shiki: 124)
        let otherYear = liberty(2, year: 2025, shiki: 222)
        let fresh = RecommendationCatalog.distinct(
            [sameID, first, secondSeason, go("renamed-55", "Новое название"), conflicting, otherYear],
            after: [], excluding: first)
        #expect(fresh.map(\.id) == [secondSeason.id, conflicting.id])
        let repeated = RecommendationCatalog.distinct(fresh, after: fresh, excluding: first)
        #expect(repeated.isEmpty)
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
