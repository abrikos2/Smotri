import Foundation

struct ShikimoriRelated: Decodable {
    struct Anime: Decodable {
        let id: Int
        let name: String
        let russian: String?
        struct Poster: Decodable { let original: String? }
        var image: Poster? = nil

        var title: String { russian?.isEmpty == false ? russian ?? name : name }
        var posterURL: URL? {
            guard let raw = image?.original,
                  let url = URL(string: raw, relativeTo: URL(string: "https://shikimori.io"))?.absoluteURL,
                  url.scheme == "https", url.host != nil else { return nil }
            return url
        }
    }
    let relation: String
    let anime: Anime?
}

enum ShikimoriClient {
    static func seasons(for id: Int) async throws -> [ShikimoriRelated.Anime] {
        guard let url = URL(string: "https://shikimori.io/api/animes/\(id)/related") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("Smotri macOS", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode([ShikimoriRelated].self, from: data)
            .filter { ["prequel", "sequel"].contains($0.relation.lowercased()) }
            .compactMap(\.anime)
    }
}


/// Prefer AniLiberty cards for releases already represented by their external ID.
func unrepresentedRelatedSeasons(_ items: [ShikimoriRelated.Anime], releases: [Release], currentID: Int?) -> [ShikimoriRelated.Anime] {
    var seen = Set(releases.compactMap { $0.shikimori?.id })
    if let currentID { seen.insert(currentID) }
    return items.filter { item in
        guard seen.insert(item.id).inserted else { return false }
        // Some franchise results lack an external ID. Only suppress a unique
        // exact name match in that case, never merge conflicting known IDs.
        let names = Set([item.name, item.title].map(matchKey).filter { $0.count >= 5 })
        let matches = releases.filter { release in
            release.shikimori?.id == nil &&
            [release.name.main, release.name.english].compactMap { $0 }.map(matchKey).contains { names.contains($0) }
        }
        return matches.count != 1
    }
}
