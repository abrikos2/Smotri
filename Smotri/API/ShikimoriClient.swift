import Foundation

struct ShikimoriRelated: Decodable {
    struct Anime: Decodable {
        let id: Int
        let name: String
        let russian: String?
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
