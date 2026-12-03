import Foundation

func matchKey(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        .map(String.init).joined()
}

func matches(_ release: Release, _ other: AnimeGoTitle) -> Bool {
    guard let year = release.year, year == other.year,
          let english = release.name.english, let otherEnglish = other.english else { return false }
    let key = matchKey(english)
    return key.count >= 5 && key == matchKey(otherEnglish)
}

func matchesYummy(_ release: Release, _ other: YummyTitle) -> Bool {
    if let first = release.shikimori?.id, let second = other.remoteIDs?.shikimoriID {
        return first == second
    }
    guard let year = release.year, year == other.year else { return false }
    let name = matchKey(release.name.main)
    return name.count >= 5 && name == matchKey(other.title)
}

