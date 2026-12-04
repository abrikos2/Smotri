import Foundation

func matchKey(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        .map(String.init).joined()
}

func matches(_ release: Release, _ other: AnimeGoTitle) -> Bool {
    guard let year = release.year, year == other.year else { return false }
    if let english = release.name.english, let otherEnglish = other.english {
        let key = matchKey(english)
        if key.count >= 5 && key == matchKey(otherEnglish) { return true }
    }
    // Localized names may differ from the English transliteration; still require
    // exact normalized Russian title and release year, never a partial match.
    let key = matchKey(release.name.main)
    return key.count >= 5 && key == matchKey(other.title)
}

func matchesYummy(_ release: Release, _ other: YummyTitle) -> Bool {
    if let first = release.shikimori?.id, let second = other.remoteIDs?.shikimoriID {
        return first == second
    }
    if let a = release.year, let b = other.year, a != b { return false }
    let name = matchKey(release.name.main)
    let sameName = name.count >= 5 && name == matchKey(other.title)
    let sameYear = release.year != nil && release.year == other.year
    if sameYear && (sameName || sharedCatalogName([release.name.main, release.name.english].compactMap { $0 }, other.catalogTitleNames)) { return true }
    // A second independent exact identifier can compensate for an absent year,
    // but never for conflicting years or known external IDs.
    if let alias = release.alias {
        let key = matchKey(alias)
        if key.count >= 8 && key == matchKey(other.alias) {
            return sameYear || sameName
        }
    }
    return false
}



/// Search relevance is deliberately independent of release identity matching.
/// Fuzzy results may be shown, but must never merge episodes of different seasons.
func titleSearchScore(query: String, names: [String]) -> Int {
    let q = matchKey(query)
    guard !q.isEmpty else { return 0 }
    return names.map { name -> Int in
        let n = matchKey(name)
        guard !n.isEmpty else { return 0 }
        if n == q { return 10000 }
        if n.hasPrefix(q) { return 8000 - min(1000, n.count - q.count) }
        if n.contains(q) { return 6000 - min(1000, n.count - q.count) }
        let queryWords = Set(searchWords(query))
        let words = Set(searchWords(name))
        let overlap = queryWords.intersection(words).count
        if !queryWords.isEmpty, overlap == queryWords.count {
            return 5000 - min(1000, max(0, words.count - overlap))
        }
        let a = Array(q.prefix(160)), b = Array(n.prefix(160))
        var previous = Array(0...b.count)
        for (i, char) in a.enumerated() {
            var next = [i + 1]
            for (j, other) in b.enumerated() {
                next.append(min(next[j] + 1, previous[j + 1] + 1, previous[j] + (char == other ? 0 : 1)))
            }
            previous = next
        }
        let maxLength = max(a.count, b.count)
        return max(0, (maxLength - (previous.last ?? maxLength)) * 3000 / maxLength)
    }.max() ?? 0
}

private func searchWords(_ text: String) -> [String] {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
}

func uniqueMatch<T>(_ values: [T], where predicate: (T) -> Bool) -> T? {
    let found = values.filter(predicate)
    return found.count == 1 ? found.first : nil
}

func matchesExternalTitles(_ go: AnimeGoTitle, _ yummy: YummyTitle) -> Bool {
    guard let year = go.year, year == yummy.year else { return false }
    return sharedCatalogName(go.searchNames, yummy.catalogTitleNames)
}

/// Exact catalog names, not slugs or fuzzy search scores, establish identity.
func sharedCatalogName(_ first: [String], _ second: [String]) -> Bool {
    let a = Set(first.map(matchKey).filter { $0.count >= 5 })
    let b = Set(second.map(matchKey).filter { $0.count >= 5 })
    return !a.isDisjoint(with: b)
}

/// Bound secondary lookups; preserve punctuation and season numbers.
func catalogLookupNames(_ names: [String]) -> [String] {
    var seen = Set<String>()
    return Array(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { $0.count >= 3 && $0.count <= 200 && seen.insert(matchKey($0)).inserted }.prefix(4))
}

/// Query every bounded alternate name, retaining distinct provider IDs.
@MainActor
func discoverCatalogCandidates<T: Identifiable>(
    names: [String],
    search: (String) async throws -> [T],
    onError: (Error) -> Void
) async throws -> [T] {
    var result: [T] = []
    var seen = Set<T.ID>()
    for name in catalogLookupNames(names) {
        try Task.checkCancellation()
        do {
            let values = try await search(name)
            try Task.checkCancellation()
            result += values.filter { seen.insert($0.id).inserted }
        } catch {
            try Task.checkCancellation()
            onError(error)
        }
    }
    return result
}

enum SearchSuggestion: Identifiable {
    case liberty(Release)
    case animeGo(AnimeGoTitle)
    case yummy(YummyTitle)

    var id: String {
        switch self {
        case .liberty(let value): "liberty:\(value.id)"
        case .animeGo(let value): "animego:\(value.id)"
        case .yummy(let value): "yummy:\(value.id)"
        }
    }
    var names: [String] {
        switch self {
        case .liberty(let value): value.searchNames
        case .animeGo(let value): value.searchNames
        case .yummy(let value): value.searchNames
        }
    }

    var provider: PlaybackProviderID {
        switch self {
        case .liberty: .aniLiberty
        case .animeGo: .animeGo
        case .yummy: .yummy
        }
    }

    var presentation: TitlePresentation {
        switch self {
        case .liberty(let value): TitlePresentation(value)
        case .animeGo(let value): TitlePresentation(value)
        case .yummy(let value): TitlePresentation(value)
        }
    }
}

extension SearchSuggestion {
    var year: Int? { presentation.year }
    var shikimoriID: Int? {
        switch self {
        case .liberty(let value): value.shikimori?.id
        case .yummy(let value): value.remoteIDs?.shikimoriID
        case .animeGo: nil
        }
    }

    /// The search UI may hide an exact-name duplicate with missing metadata,
    /// but must never equate conflicting years or known external identifiers.
    /// This is presentation-only: the player still requires confirmed matching.
    func representsSameSearchTitle(as other: SearchSuggestion) -> Bool {
        guard provider != other.provider else { return false }
        if let a = shikimoriID, let b = other.shikimoriID { return a == b }
        if let a = year, let b = other.year, a != b { return false }
        if year != nil, other.year != nil {
            switch (self, other) {
            case (.liberty(let a), .animeGo(let b)), (.animeGo(let b), .liberty(let a)):
                if matches(a, b) { return true }
            case (.liberty(let a), .yummy(let b)), (.yummy(let b), .liberty(let a)):
                if matchesYummy(a, b) { return true }
            case (.animeGo(let a), .yummy(let b)), (.yummy(let b), .animeGo(let a)):
                if matchesExternalTitles(a, b) { return true }
            default: break
            }
        }
        let title = matchKey(presentation.title)
        return title.count >= 5 && title == matchKey(other.presentation.title)
    }
}

/// A result groups only unambiguous cross-provider duplicates, not fuzzy matches.
struct GroupedSearchSuggestion: Identifiable {
    let primary: SearchSuggestion
    let members: [SearchSuggestion]
    var id: String { primary.id }

    // Display ranking is independent of playback routing. A confirmed native
    // release should own the playback session even when an external alias ranks higher.
    var playbackPrimary: SearchSuggestion {
        if let native = members.first(where: { $0.provider == .aniLiberty }) { return native }
        return primary
    }

    var providersLabel: String {
        members.sorted { $0.provider.priority < $1.provider.priority }
            .map { $0.provider.rawValue }.joined(separator: " · ")
    }
}

func groupedSearchSuggestions(_ results: [SearchSuggestion], query: String) -> [GroupedSearchSuggestion] {
    var seen = Set<String>()
    let ranked = results.filter { seen.insert($0.id).inserted }.enumerated().map { entry in
        (result: entry.element, score: titleSearchScore(query: query, names: entry.element.names), index: entry.offset)
    }.sorted { a, b in
        if a.score != b.score { return a.score > b.score }
        if a.result.provider.priority != b.result.provider.priority { return a.result.provider.priority < b.result.provider.priority }
        return a.index < b.index
    }.map(\.result)

    func uniquePair(_ a: SearchSuggestion, _ b: SearchSuggestion) -> Bool {
        guard a.representsSameSearchTitle(as: b) else { return false }
        return ranked.filter { $0.provider == b.provider && a.representsSameSearchTitle(as: $0) }.count == 1
            && ranked.filter { $0.provider == a.provider && b.representsSameSearchTitle(as: $0) }.count == 1
    }
    var used = Set<String>()
    var groups: [GroupedSearchSuggestion] = []
    for primary in ranked where !used.contains(primary.id) {
        var members = [primary]
        used.insert(primary.id)
        for candidate in ranked where !used.contains(candidate.id) {
            // Require every pair to agree: a third provider must not bridge
            // two incompatible seasons or remakes.
            if members.allSatisfy({ uniquePair($0, candidate) }) {
                members.append(candidate)
                used.insert(candidate.id)
            }
        }
        groups.append(GroupedSearchSuggestion(primary: primary, members: members))
    }
    return groups
}

/// Some upstream search indexes are sensitive to case and terminal punctuation.
func releaseSearchQueries(_ query: String) -> [String] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let plain = trimmed.trimmingCharacters(in: .punctuationCharacters)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let sentenceCase = plain.prefix(1).uppercased() + plain.dropFirst()
    var seen = Set<String>()
    return [trimmed, sentenceCase, plain].filter { !$0.isEmpty && seen.insert($0).inserted }
}
