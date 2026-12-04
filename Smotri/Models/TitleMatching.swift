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
    guard let year = release.year, year == other.year else { return false }
    let name = matchKey(release.name.main)
    if name.count >= 5 && name == matchKey(other.title) { return true }
    if let alias = release.alias {
        let key = matchKey(alias)
        if key.count >= 8 && key == matchKey(other.alias) { return true }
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
    let key = matchKey(go.title)
    return key.count >= 5 && key == matchKey(yummy.title)
}
