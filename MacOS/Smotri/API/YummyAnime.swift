import Foundation
import Observation



@MainActor
@Observable
final class YummyAnime {
    static let publicAppKey = "367704eb-9327-4965-88d0-68938534c23d"
    static let shared = YummyAnime(secrets: .shared, session: AccountRedirects.session)
    private let account = "account.yummy.application-key.v2"
    private let userAccount = "account.yummy.user-token.v2"
    private var cachedKey: String?
    private(set) var isSignedIn = false
    var hasKey: Bool { cachedKey != nil }
    var usesPublicKey: Bool { cachedKey == Self.publicAppKey }
    private(set) var revision = 0

    private let secrets: AccountSecrets
    private let accountSession: URLSession
    private var userToken: String?
    private(set) var sessionID: String?

    init(secrets: AccountSecrets, session: URLSession) {
        self.secrets = secrets
        accountSession = session
        cachedKey = secrets.string(account).flatMap { $0.isEmpty ? nil : $0 } ?? Self.publicAppKey
        userToken = secrets.string(userAccount)
        isSignedIn = userToken != nil
        sessionID = isSignedIn ? secrets.identifier(userAccount) : nil
    }

    func saveKey(_ key: String) throws {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw URLError(.userAuthenticationRequired) }
        try secrets.save(Data(value.utf8), account)
        if cachedKey != value && isSignedIn { try logout() }
        cachedKey = value
        revision += 1
    }

    func deleteKey() throws {
        try logout()
        secrets.remove(account)
        cachedKey = Self.publicAppKey
        revision += 1
    }

    private struct CatalogResponse<Value: Decodable>: Decodable { let response: Value }

    func catalogRequest<Value: Decodable>(path: String, items: [URLQueryItem] = []) async throws -> Value {
        guard let key = loadKey() else { throw URLError(.userAuthenticationRequired) }
        let version = revision
        var parts = URLComponents(string: "https://api.yani.tv")!
        parts.path = path
        if !items.isEmpty { parts.queryItems = items }
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(key, forHTTPHeaderField: "X-Application")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ru", forHTTPHeaderField: "Lang")
        let (data, response) = try await accountSession.data(for: request)
        guard version == revision else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(CatalogResponse<Value>.self, from: data).response
    }

    func search(_ query: String) async throws -> [YummyTitle] {
        struct Response: Decodable { let response: [YummyTitle] }
        guard let key = loadKey() else { throw URLError(.userAuthenticationRequired) }
        var components = URLComponents(string: "https://api.yani.tv/anime")
        var queryItems = [URLQueryItem(name: "limit", value: "30")]
        if !query.isEmpty { queryItems.append(URLQueryItem(name: "q", value: query)) }
        components?.queryItems = queryItems
        guard let url = components?.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "X-Application")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ru", forHTTPHeaderField: "Lang")
        let (data, response) = try await accountSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw YummyError.http(http.statusCode) }
        return try JSONDecoder().decode(Response.self, from: data).response
    }

    func viewingOrder(for source: CatalogPlaybackSource, knownID: Int?) async throws -> (Int, [YummyTitle])? {
        struct Detail: Decodable {
            let anime_id: Int
            let viewing_order: [YummyTitle]?
        }
        let id: Int
        var matches: [YummyTitle] = []
        if case .yummy(let title) = source { id = title.id }
        else if let knownID { id = knownID }
        else {
            matches = try await search(source.metadata.title)
            guard let match = uniqueMatch(matches, where: {
                source.metadata.confirmsIdentity(with: CatalogTitleMetadata($0))
            }) else { return nil }
            id = match.id
        }
        guard id > 0 else { return nil }
        let detail: Detail = try await catalogRequest(path: "/anime/\(id)")
        guard detail.anime_id == id, let order = detail.viewing_order else { return nil }
        // The order omits remote_ids. Join catalog metadata by provider ID only.
        if matches.isEmpty, order.count > 1, let first = order.first {
            matches = (try? await search(first.title)) ?? []
        }
        try Task.checkCancellation()
        return (id, order.map { entry in
            matches.first { $0.id == entry.id && $0.year == entry.year && $0.remoteIDs?.shikimoriID != nil } ?? entry
        })
    }

    func detail(for title: YummyTitle) async throws -> YummyTitle {
        guard title.id > 0 else { throw URLError(.badURL) }
        guard let key = loadKey() else { throw URLError(.userAuthenticationRequired) }
        guard let url = URL(string: "https://api.yani.tv/anime/\(title.id)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "X-Application")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ru", forHTTPHeaderField: "Lang")
        // Read-only detail, no account token or proxy retry for explicit denials.
        let (data, response) = try await accountSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw YummyError.http(http.statusCode) }
        let detail = try JSONDecoder().decode(YummyDetailResponse.self, from: data).response
        return try title.enriched(with: detail)
    }

    func titles(shikimoriID: Int) async throws -> [YummyTitle] {
        struct Response: Decodable { let response: [YummyTitle] }
        guard let key = loadKey() else { throw URLError(.userAuthenticationRequired) }
        var components = URLComponents(string: "https://api.yani.tv/anime")
        components?.queryItems = [URLQueryItem(name: "shikimori_ids", value: String(shikimoriID)),
                                  URLQueryItem(name: "limit", value: "30")]
        guard let url = components?.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "X-Application")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ru", forHTTPHeaderField: "Lang")
        let (data, response) = try await accountSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw YummyError.http(http.statusCode) }
        return try JSONDecoder().decode(Response.self, from: data).response
            .filter { $0.remoteIDs?.shikimoriID == shikimoriID }
    }

    func login(login: String, password: String) async throws {
        struct Body: Encodable {
            let login: String
            let password: String
            let need_json = true
        }
        struct Response: Decodable {
            struct Result: Decodable { let success: Bool; let token: String? }
            let response: Result
        }
        guard let key = loadKey() else { throw URLError(.userAuthenticationRequired) }
        guard let url = URL(string: "https://api.yani.tv/profile/login") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "X-Application")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(Body(login: login, password: password))
        let version = revision
        let (data, response) = try await accountSession.data(for: request)
        guard version == revision else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw YummyError.http(http.statusCode) }
        let result = try JSONDecoder().decode(Response.self, from: data).response
        guard result.success, let token = result.token, !token.isEmpty else { throw URLError(.userAuthenticationRequired) }
        try secrets.save(Data(token.utf8), userAccount)
        userToken = token
        sessionID = secrets.identifier(userAccount)
        isSignedIn = true
        revision += 1
    }

    func logout() throws {
        secrets.remove(userAccount)
        userToken = nil
        sessionID = nil
        isSignedIn = false
        revision += 1
    }

    func listItems() async throws -> [YummyListItem] {
        struct Profile: Decodable {
            struct User: Decodable { let id: Int }
            let response: User
        }
        struct Response: Decodable { let response: [YummyListItem] }
        let version = revision
        let profile: Profile = try await authenticatedRequest(path: "/profile")
        guard version == revision else { throw CancellationError() }
        let response: Response = try await authenticatedRequest(path: "/users/\(profile.response.id)/lists")
        return response.response
    }

    func setFavorite(animeID: Int, added: Bool) async throws {
        struct Result: Decodable { let response: Bool }
        guard animeID > 0 else { throw URLError(.badURL) }
        let body = added ? try JSONEncoder().encode(["date": Int(Date().timeIntervalSince1970)]) : nil
        let result: Result = try await authenticatedRequest(path: "/anime/\(animeID)/list/fav",
                                                             method: added ? "PUT" : "DELETE", body: body)
        guard result.response else { throw URLError(.badServerResponse) }
    }

    func setList(animeID: Int, category: BookmarkCategory?) async throws {
        struct Response: Decodable {
            struct Value: Decodable { let success: Bool? }
            let response: Value?
        }
        struct Body: Encodable { let list: Int }
        let listID: Int?
        switch category {
        case .favorites: return try await setFavorite(animeID: animeID, added: true)
        case .watching: listID = 0
        case .planned: listID = 1
        case .watched: listID = 2
        case .dropped: listID = 3
        case .paused: listID = 5
        case nil: listID = nil
        }
        if let listID {
            let body = try JSONEncoder().encode(Body(list: listID))
            let result: Response = try await authenticatedRequest(path: "/anime/\(animeID)/list",
                                                                   method: "PUT", body: body)
            guard result.response?.success == true else { throw URLError(.badServerResponse) }
        } else {
            struct DeleteResponse: Decodable { let response: Bool }
            let result: DeleteResponse = try await authenticatedRequest(path: "/anime/\(animeID)/list",
                                                                         method: "DELETE")
            guard result.response else { throw URLError(.badServerResponse) }
        }
    }

    func authenticatedRequest<T: Decodable>(path: String, method: String = "GET", body: Data? = nil) async throws -> T {
        guard let key = loadKey(),
              let token = userToken else {
            throw URLError(.userAuthenticationRequired)
        }
        guard let url = URL(string: "https://api.yani.tv" + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(key, forHTTPHeaderField: "X-Application")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let version = revision
        let (data, response) = try await accountSession.data(for: request)
        guard version == revision else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if [401, 403].contains(http.statusCode) { throw URLError(.userAuthenticationRequired) }
        guard (200..<300).contains(http.statusCode) else { throw YummyError.http(http.statusCode) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func videos(animeID: Int) async throws -> [YummyVideo] {
        struct Response: Decodable { let response: [YummyVideo] }
        guard let key = loadKey() else { throw URLError(.userAuthenticationRequired) }
        guard let url = URL(string: "https://api.yani.tv/anime/\(animeID)/videos") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "X-Application")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ru", forHTTPHeaderField: "Lang")
        let (data, response) = try await accountSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw YummyError.http(http.statusCode) }
        let decodeTask = Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode(Response.self, from: data).response.filter { $0.url != nil && $0.episode != nil }
        }
        return try await withTaskCancellationHandler {
            try await decodeTask.value
        } onCancel: {
            decodeTask.cancel()
        }
    }

    func voices(animeID: Int, episode: Int) async throws -> [AnimeGoVoice] {
        let videos = try await videos(animeID: animeID)
        var seen = Set<String>()
        return videos.compactMap { video in
            guard video.episode == episode,
                  let label = video.data?.dubbing, !label.isEmpty,
                  let url = video.url, ["aniboom.one", "aniboom.tv"].contains(url.host ?? ""),
                  seen.insert(label).inserted else { return nil }
            return AnimeGoVoice(name: label, embedURL: url, source: "YummyAnime")
        }
    }

    private func loadKey() -> String? { cachedKey }
}

enum YummyError: LocalizedError {
    case http(Int)
    var errorDescription: String? {
        switch self {
        case .http(420): "YummyAnime требует проверку CAPTCHA. Вход через CAPTCHA пока не поддерживается."
        case .http(401): "YummyAnime не принял логин или пароль."
        case .http(let code): "YummyAnime: HTTP \(code)"
        }
    }
}

extension YummyAnime {
    func updates() async throws -> [FeedTitle] {
        struct Item: Decodable {
            let title: YummyTitle
            let episode: String?
            enum CodingKeys: String, CodingKey { case episode = "ep_title" }
            init(from decoder: Decoder) throws {
                title = try YummyTitle(from: decoder)
                episode = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .episode)
            }
        }
        struct Response: Decodable {
            struct Feed: Decodable { let new_videos: [Item] }
            let response: Feed
        }
        guard let key = loadKey() else { return [] }
        var request = URLRequest(url: URL(string: "https://api.yani.tv/feed")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(key, forHTTPHeaderField: "X-Application")
        request.setValue("ru", forHTTPHeaderField: "Lang")
        let (data, response) = try await accountSession.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let rows = try JSONDecoder().decode(Response.self, from: data).response.new_videos
        return FeedTitle.interleaved([rows.compactMap { row in
            guard let number = row.episode.flatMap(Int.init), number > 0 else { return nil }
            return FeedTitle(.yummy(row.title), episode: Double(number))
        }])
    }
}
