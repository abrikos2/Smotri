import Foundation

struct SeasonContinuation: Identifiable {
    let source: CatalogPlaybackSource
    let automatic: Bool
    var id: String { source.metadata.provider.rawValue + ":" + source.metadata.providerID }
    var title: String { source.metadata.title }

    // Franchise order alone includes films, specials and spin-offs. Only
    // adjacent numbered TV seasons of the same name can use this fallback.
    static func numbered(after current: Release, franchises: [Franchise]) -> [Self] {
        func parts(_ title: String) -> (String, Int) {
            let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let match = clean.firstMatch(of: /(?i)\s+(?:сезон\s+)?([1-9][0-9]?)(?:\s+сезон)?[!.]?$/),
                  let n = Int(match.1) else { return (matchKey(clean), 1) }
            return (matchKey(String(clean[..<match.range.lowerBound])), n)
        }
        let (base, number) = parts(current.name.main)
        guard !base.isEmpty, current.isOngoing != true else { return [] }
        var byNumber: [Int: [Int: Release]] = [:]
        for franchise in franchises {
            let entries = franchise.franchiseReleases ?? []
            guard let from = entries.first(where: { $0.release.id == current.id }),
                  from.release.type?.value?.uppercased() == "TV", from.release.isOngoing != true,
                  let start = from.sortOrder else { continue }
            for entry in entries {
                let next = entry.release
                let (name, n) = parts(next.name.main)
                guard let order = entry.sortOrder, order > start, next.id != current.id,
                      next.type?.value?.uppercased() == "TV", name == base, n > number,
                      next.year ?? 0 >= current.year ?? 0 else { continue }
                byNumber[n, default: [:]][next.id] = next
            }
        }
        var result: [Self] = []
        var expected = number + 1
        while let choices = byNumber[expected], choices.count == 1, let next = choices.values.first,
              next.availabilityError == nil, next.latestEpisodeNumber != 0 {
            result.append(Self(source: .aniLiberty(next), automatic: result.isEmpty))
            expected += 1
        }
        return result
    }

    static func directSequels(_ relations: [ShikimoriRelated], excluding current: Int) -> [ShikimoriRelated.Anime] {
        var seen = Set([current])
        return relations.compactMap { relation in
            guard relation.relation.lowercased() == "sequel", let anime = relation.anime,
                  anime.kind?.lowercased() == "tv", anime.status != "anons", anime.id > 0,
                  seen.insert(anime.id).inserted else { return nil }
            return anime
        }
    }

    static func linked(id: Int, releases: [Release]) async throws -> [Self] {
        let direct = directSequels(try await ShikimoriClient.relations(for: id), excluding: id)
        var choices: [Self] = []
        for sequel in direct {
            try Task.checkCancellation()
            var candidates = releases.filter { $0.shikimori?.id == sequel.id }
            if candidates.isEmpty {
                candidates = (try? await AniAPI.searchReleases(sequel.title))?.filter { $0.shikimori?.id == sequel.id } ?? []
            }
            if candidates.count == 1, let match = candidates.first, match.availabilityError == nil {
                choices.append(Self(source: .aniLiberty(match), automatic: direct.count == 1))
            } else if YummyAnime.shared.hasKey, let titles = try? await YummyAnime.shared.titles(shikimoriID: sequel.id),
                      titles.count == 1, let match = titles.first, match.remoteIDs?.shikimoriID == sequel.id {
                choices.append(Self(source: .yummy(match), automatic: direct.count == 1))
            }
        }
        return choices
    }
}
