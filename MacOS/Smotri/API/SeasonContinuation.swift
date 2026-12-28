import Foundation

struct SeasonContinuation: Identifiable {
    let source: CatalogPlaybackSource
    var automatic: Bool
    var isCurrent = false
    var isSeries: Bool {
        if case .yummy(let title) = source, let kind = title.type?.alias {
            return ["tv", "short-tv", "ona"].contains(kind)
        }
        guard case .aniLiberty(let release) = source, let kind = release.type?.value?.uppercased() else { return true }
        return ["TV", "TV_SHORT", "ONA", "WEB"].contains(kind)
    }
    var available: Bool {
        if case .aniLiberty(let release) = source, release.availabilityError != nil { return false }
        return !source.announced && !AnnouncementIndex.shared.contains(source.suggestion)
    }
    var id: String { source.metadata.provider.rawValue + ":" + source.metadata.providerID }
    var title: String { source.metadata.title }

    private struct Position: Hashable {
        let season: Int
        let part: Int
        var nextPart: Self { .init(season: season, part: part + 1) }
        var nextSeason: Self { .init(season: season + 1, part: 1) }
    }

    /// Keep a split cour separate from the season number. For example, the
    /// successor to S2 can be S2 Part 2, even if S3 already has a catalog card.
    private struct SeriesTitle {
        let base: String
        let position: Position
        let edition: String

        init(_ text: String) {
            var name = text.replacingOccurrences(of: "|", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if let suffix = name.firstMatch(of: /(?i)\s*[–—-]\s*(новый дубляж|новая озвучка)$/) {
                edition = matchKey(String(suffix.1))
                name = String(name[..<suffix.range.lowerBound])
            } else { edition = "" }
            var part = 1
            if let suffix = name.firstMatch(of: /(?i)[\s.:,–—\-(]+(?:часть|part|cour)\s*[-.№#]?\s*([1-9][0-9]?)\s*[!.)]?$/) {
                part = Int(suffix.1) ?? 1
                name = String(name[..<suffix.range.lowerBound])
            } else if let suffix = name.firstMatch(of: /(?i)[\s.:,–—\-(]+([1-9][0-9]?)(?:-я|st|nd|rd|th)?\s+(?:часть|part|cour)[!.)]?$/) {
                part = Int(suffix.1) ?? 1
                name = String(name[..<suffix.range.lowerBound])
            }
            var season = 1
            if let suffix = name.firstMatch(of: /\s+R([1-9][0-9]?)$/) {
                season = Int(suffix.1) ?? 1
                name = String(name[..<suffix.range.lowerBound])
                if let root = name.split(separator: ":").first, matchKey(String(root)).count >= 5 {
                    name = String(root)
                }
            } else if let suffix = name.firstMatch(of: /(?i)[\s.:,–—(]+(?:(?:сезон|season|тв)\s*[-.№#]?\s*)?([1-9][0-9]?)(?:(?:-й|st|nd|rd|th)?\s+(?:сезон|season))?[!.)]?$/) {
                season = Int(suffix.1) ?? 1
                name = String(name[..<suffix.range.lowerBound])
            }
            base = matchKey(name)
            position = Position(season: season, part: part)
        }
    }

    /// Shelf identity only. Never use a franchise key to merge playback or history.
    static func recommendationRoot(_ text: String, excludingSequels: Bool = true) -> String? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.contains(/(?i)(?:№|номер|no\.?)\s*\d+$/) { return matchKey(name) }
        let series = SeriesTitle(name)
        if excludingSequels {
            guard series.position == Position(season: 1, part: 1) else { return nil }
            let numbered = /(?i)(?:^|[\s.:(\[,–—-])(?:сезон|season|тв|часть|part|cour|stage|s)\s*[-.№#]?\s*0?(?:[2-9]|[1-9]\d+)\b/
            let ordinal = /(?i)\b(?:[2-9]|[1-9]\d+)(?:-й|-я|nd|rd|th)?\s+(?:сезон|season|часть|part|cour|stage)\b/
            let subtitle = /(?:\s|:)(?:II|III|IV|V|VI|VII|VIII|IX|[2-9])(?:$|[.!:)\]–—-])/
            let extra = /(?i)(?:^|[\s:(\[])(?:финал|продолжение|ова|ova|after story|the final|второй залп)\b/
            if name.contains(numbered) || name.contains(ordinal) || name.contains(subtitle) || name.contains(extra) { return nil }
            let words = searchWords(name)
            let units = ["сезон", "часть", "стадия", "акт", "season", "part", "cour", "stage", "act"]
            let later = /(?:втор|трет|четверт|пят|шест|седьм|восьм|девят|десят|последн|финальн)(?:ой|ий|ый|ая|яя)|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|final|ii|iii|iv|v|vi|vii|viii|ix/
            for (a, b) in zip(words, words.dropFirst()) {
                if (units.contains(a) && b.wholeMatch(of: later) != nil) ||
                    (units.contains(b) && a.wholeMatch(of: later) != nil) { return nil }
            }
        }
        return series.base
    }

    static func numbered(after current: Release, franchises: [Franchise]) -> [Self] {
        let title = SeriesTitle(current.name.main)
        guard !title.base.isEmpty, !current.isAnnouncement, current.isOngoing != true else { return [] }
        var choices: [Position: [Int: Franchise.Entry]] = [:]
        for franchise in franchises {
            let entries = franchise.franchiseReleases ?? []
            guard let from = entries.first(where: { $0.release.id == current.id }),
                  from.release.type?.value?.uppercased() == "TV", from.release.isOngoing != true,
                  let start = from.sortOrder else { continue }
            for entry in entries {
                let next = entry.release
                guard let order = entry.sortOrder, order > start, next.id != current.id,
                      next.type?.value?.uppercased() == "TV",
                      next.year ?? 0 >= current.year ?? 0 else { continue }
                if let original = current.shikimori?.id, original == next.shikimori?.id { continue }
                let candidate = SeriesTitle(next.name.main)
                guard candidate.base == title.base, candidate.edition == title.edition else { continue }
                choices[candidate.position, default: [:]][next.id] = entry
            }
        }
        var result: [Self] = []
        var previous = title.position
        var previousOrder = Int.min
        var previousYear = current.year ?? 0
        while !choices.isEmpty {
            // A missing, ambiguous or unavailable part must never be skipped.
            let expected: Position
            if choices[previous.nextPart] != nil { expected = previous.nextPart }
            else {
                guard !choices.keys.contains(where: { $0.season == previous.season && $0.part > previous.part }) else { break }
                expected = previous.nextSeason
            }
            guard let options = choices.removeValue(forKey: expected), options.count == 1,
                  let entry = options.values.first, let order = entry.sortOrder, order > previousOrder else { break }
            let next = entry.release
            guard next.availabilityError == nil, !next.isAnnouncement, next.latestEpisodeNumber != 0,
                  (next.year ?? previousYear) >= previousYear else { break }
            result.append(Self(source: .aniLiberty(next), automatic: result.isEmpty))
            if next.isOngoing == true { break }
            previous = expected
            previousOrder = order
            previousYear = next.year ?? previousYear
        }
        return result
    }

    /// Some providers keep the numbering of a split season through the break.
    /// Only accept a continuous ordinal when both the part and the boundary agree.
    func firstEpisode(in episodes: [CatalogEpisode], after previous: CatalogTitleMetadata,
                      finalNumber: Double?) -> CatalogEpisode? {
        let available = episodes.filter { !$0.placeholder || !$0.playbackSites.isEmpty }
        if let first = available.first(where: { $0.number == 1 }) { return first }
        let before = SeriesTitle(previous.title)
        let after = SeriesTitle(title)
        guard before.base == after.base, before.position.nextPart == after.position,
              let finalNumber, finalNumber > 0, finalNumber.rounded() == finalNumber,
              let first = available.min(by: { $0.number < $1.number }),
              first.number == finalNumber + 1 else { return nil }
        return first
    }

    private var television: Bool {
        switch source {
        case .aniLiberty(let release): return release.type?.value?.uppercased() == "TV"
        case .yummy(let title): return title.type?.alias == "tv"
        case .animeGo: return false
        }
    }

    var cardTitle: String {
        title.replacing(/(?i)\s*[|.]\s*часть\s+[0-9]+$/, with: "")
    }

    func subtitle(in seasons: [Self]) -> String? {
        let year = source.metadata.year.flatMap { $0 > 0 ? String($0) : nil }
        let tv = seasons.filter(\.television)
        if television, let first = tv.first {
            let root = SeriesTitle(first.title).base
            let family = tv.filter {
                let prefix = String($0.title.prefix { $0 != ":" })
                return SeriesTitle(prefix).base == root
            }
            if family.count > 1, family.contains(where: { $0.id == id }),
               family.contains(where: { $0.title.contains(":") }) {
                var groups: [String: Int] = [:]
                var number = 0
                let parsed = SeriesTitle(title)
                for row in family {
                    let part = SeriesTitle(row.title)
                    let key = part.base + "#" + String(part.position.season)
                    if groups[key] == nil {
                        number = max(number + 1, part.position.season)
                        groups[key] = number
                    }
                    if row.id == id, let number = groups[key] {
                        let split = family.contains {
                            let other = SeriesTitle($0.title)
                            return other.base == parsed.base && other.position.season == parsed.position.season && other.position.part > 1
                        }
                        return "Сезон \(number)" + (split ? " · Часть \(parsed.position.part)" : "")
                    }
                }
            }
        }
        let series = SeriesTitle(title)
        guard isSeries, !series.base.isEmpty else { return year }
        let related = seasons.filter(\.isSeries).map { SeriesTitle($0.title) }.filter { $0.base == series.base }
        guard related.count > 1, related.filter({ $0.position == series.position }).count == 1 else {
            return year
        }
        let part = related.contains { $0.position.season == series.position.season && $0.position.part > 1 }
        return "Сезон \(series.position.season)" + (part ? " · Часть \(series.position.part)" : "")
    }

    /// The full directory is for manual navigation. Automatic playback still
    /// uses only the single verified successor, never the first item in this list.
    static func directory(current: Release, franchises: [Franchise]) -> [Self] {
        let linked = franchises.compactMap(\.franchiseReleases).filter { entries in
            entries.contains { $0.release.id == current.id }
        }
        let entries = linked.flatMap { $0 }.sorted {
            if $0.sortOrder != $1.sortOrder { return ($0.sortOrder ?? .max) < ($1.sortOrder ?? .max) }
            if $0.release.year != $1.release.year { return ($0.release.year ?? .max) < ($1.release.year ?? .max) }
            return $0.release.id < $1.release.id
        }
        let next = numbered(after: current, franchises: franchises).first?.id
        // Different dubs can be listed after every season. Preserve the first
        // occurrence's chronology while choosing the current edition.
        let edition = SeriesTitle(current.name.main).edition
        var preferred: [Int: Release] = [:]
        for entry in entries {
            let value = entry.release
            guard let id = value.shikimori?.id, id > 0 else { continue }
            if preferred[id] == nil || (preferred[id]?.id != current.id &&
                (value.id == current.id || SeriesTitle(value.name.main).edition == edition)) {
                preferred[id] = value
            }
        }
        var ids = Set<Int>()
        return entries.compactMap { entry in
            let release = entry.release.shikimori?.id.flatMap { preferred[$0] } ?? entry.release
            let active = release.id == current.id
            guard ids.insert(release.id).inserted else { return nil }
            var choice = Self(source: .aniLiberty(release), automatic: false, isCurrent: active)
            choice.automatic = choice.id == next && choice.available && !active
            return choice
        }
    }

    /// Merge confirmed prequels and sequels around the current title. Do not
    /// let a secondary source turn a duplicate part into a second "next" item.
    static func merging(_ original: [Self], current: CatalogPlaybackSource, previous: [Self], following: [Self]) -> [Self] {
        var rows = original.isEmpty ? [Self(source: current, automatic: false, isCurrent: true)] : original
        guard let currentIndex = rows.firstIndex(where: \.isCurrent) else { return rows }
        func duplicate(_ item: Self) -> Int? {
            rows.firstIndex { row in
                if row.id == item.id { return true }
                let a = row.source.metadata, b = item.source.metadata
                if let first = a.shikimoriID, let second = b.shikimoriID { return first == second }
                return a.provider != b.provider && a.confirmsIdentity(with: b)
            }
        }
        var insertion = currentIndex
        for var item in previous where duplicate(item) == nil {
            item.automatic = false
            rows.insert(item, at: insertion)
            insertion += 1
        }
        let earlier = rows[...insertion].map(\.id)
        for var item in following {
            let canAdvance = item.automatic && item.available && !rows.contains(where: \.automatic) &&
                !earlier.contains(item.id) && !current.announced
            if let position = duplicate(item) {
                if canAdvance && position > insertion && rows[position].available &&
                    !rows[(insertion + 1)..<position].contains(where: \.isSeries) {
                    rows[position].automatic = true
                }
                continue
            }
            item.automatic = canAdvance && !rows.dropFirst(insertion + 1).contains(where: \.isSeries)
            rows.append(item)
        }
        return rows
    }

    static func addingAnimeGo(_ links: [AnimeGoSearch.SeasonRelation], to rows: [Self],
                              current: CatalogPlaybackSource) -> [Self] {
        let series = SeriesTitle(current.metadata.title)
        let next = links.filter { !$0.previous }
        let previous = links.filter(\.previous).map { Self(source: .animeGo($0.title), automatic: false) }
        let following = next.map { link -> Self in
            let parsed = SeriesTitle(link.title.title)
            let consecutive = parsed.base == series.base &&
                (parsed.position == series.position.nextPart || parsed.position == series.position.nextSeason)
            return Self(source: .animeGo(link.title), automatic: !link.isONA && next.count == 1 && consecutive)
        }
        return merging(rows, current: current, previous: previous, following: following)
    }

    // Viewing order supplies navigation only. Keep verified playback sources and their autoplay flags.
    static func addingViewingOrder(_ order: [YummyTitle], anchor: Int, current: CatalogPlaybackSource,
                                   to rows: [Self]) -> [Self] {
        guard let selected = order.first(where: { $0.id == anchor }) else { return rows }
        var result = rows.isEmpty ? [Self(source: current, automatic: false, isCurrent: true)] : rows
        // A catalog ID and its localized title can link two existing providers.
        for title in order {
            guard let external = title.remoteIDs?.shikimoriID,
                  result.contains(where: { $0.source.metadata.shikimoriID == external && $0.source.metadata.year == title.year }) else { continue }
            let metadata = CatalogTitleMetadata(title)
            result.removeAll { row in
                guard case .animeGo = row.source, !row.isCurrent, !row.automatic else { return false }
                return row.source.metadata.confirmsIdentity(with: metadata)
            }
        }
        var cursor = 0
        for title in order where title.id > 0 {
            // TV viewing orders can include unrelated short ONA spin-offs.
            if title.type?.alias == "ona", selected.type?.alias != "ona" { continue }
            let item = Self(source: .yummy(title), automatic: false)
            if let index = result.firstIndex(where: { row in
                if title.id == anchor { return row.isCurrent }
                if row.id == item.id { return true }
                let a = row.source.metadata, b = item.source.metadata
                guard a.provider != b.provider else { return false }
                if a.confirmsIdentity(with: b) { return true }
                guard a.shikimoriID == nil || b.shikimoriID == nil, a.year != nil, a.year == b.year,
                      row.isSeries, item.isSeries else { return false }
                let lhs = SeriesTitle(row.title), rhs = SeriesTitle(item.title)
                return !lhs.base.isEmpty && lhs.base == rhs.base && lhs.position == rhs.position
            }) {
                cursor = index + 1
            } else if item.isSeries || title.type?.alias == "movie" || item.source.announced {
                result.insert(item, at: cursor)
                cursor += 1
            }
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

    static func supplement(id: Int, current: CatalogPlaybackSource, rows: [Self]) async throws -> [Self] {
        let relations = try await ShikimoriClient.relations(for: id)
        let sequels = directSequels(relations, excluding: id)
        let releases = rows.compactMap { row -> Release? in
            if case .aniLiberty(let value) = row.source { return value }
            return nil
        }
        var previous: [Self] = []
        var following: [Self] = []
        var seen = Set([id])
        for relation in relations {
            try Task.checkCancellation()
            let kind = relation.relation.lowercased()
            guard ["prequel", "sequel"].contains(kind), let anime = relation.anime,
                  ["tv", "ona"].contains(anime.kind?.lowercased() ?? ""), anime.id > 0, seen.insert(anime.id).inserted else { continue }
            let automatic = kind == "sequel" && sequels.count == 1 && sequels.first?.id == anime.id
            if let existing = rows.first(where: { $0.source.metadata.shikimoriID == anime.id }) {
                if automatic { following.append(Self(source: existing.source, automatic: true)) }
                continue
            }
            guard !unrepresentedRelatedSeasons([anime], releases: releases, currentID: id).isEmpty else { continue }
            let matches = try? await AniAPI.searchReleases(anime.title).filter { $0.shikimori?.id == anime.id }
            let source: CatalogPlaybackSource
            if let matches, matches.count == 1, let match = matches.first {
                source = .aniLiberty(match)
            } else if YummyAnime.shared.hasKey, let titles = try? await YummyAnime.shared.titles(shikimoriID: anime.id),
                      titles.count == 1, let match = titles.first, match.remoteIDs?.shikimoriID == anime.id {
                source = .yummy(match)
            } else { continue }
            let item = Self(source: source, automatic: automatic)
            if kind == "prequel" { previous.append(item) }
            else { following.append(item) }
        }
        return merging(rows, current: current, previous: previous, following: following)
    }
}
