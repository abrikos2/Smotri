import Foundation
import Observation

struct DeviceAuthorization {
    let code: String
    let deviceID: String
    let expiresAt: Date
}

@MainActor
@Observable
final class AniLibertyAccount {
    static let shared = AniLibertyAccount(secrets: .shared, session: AccountRedirects.session)
    private let tokenKey = "account.aniliberty.token.v2"
    private(set) var token: String?
    var error: String?
    var warning: String?
    var loading = false

    private let secrets: AccountSecrets
    let session: URLSession
    private(set) var sessionID: String?

    init(secrets: AccountSecrets, session: URLSession) {
        self.secrets = secrets
        self.session = session
        token = secrets.string(tokenKey)
        sessionID = token == nil ? nil : secrets.identifier(tokenKey)
    }

    func login(login: String, password: String) async -> Bool {
        struct Credentials: Encodable { let login: String; let password: String }
        struct Response: Decodable { let token: String }
        loading = true
        error = nil
        warning = nil
        defer { loading = false }
        do {
            let (data, status) = try await post("/accounts/users/auth/login",
                                                body: Credentials(login: login, password: password))
            guard (200..<300).contains(status) else {
                error = status == 401 ? "Неверная почта, логин или пароль" : "Ошибка входа: HTTP \(status)"
                return false
            }
            let value = try JSONDecoder().decode(Response.self, from: data).token
            guard storeSession(value) else { return false }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func startDeviceAuthorization() async throws -> DeviceAuthorization {
        struct Request: Encodable {
            let deviceID: String
            enum CodingKeys: String, CodingKey { case deviceID = "device_id" }
        }
        struct Response: Decodable {
            struct OTP: Decodable {
                let code: String
                enum CodingKeys: String, CodingKey { case code }
                init(from decoder: Decoder) throws {
                    let box = try decoder.container(keyedBy: CodingKeys.self)
                    if let text = try? box.decode(String.self, forKey: .code) { code = text }
                    else { code = String(try box.decode(Int.self, forKey: .code)) }
                }
            }
            let otp: OTP
            let remainingTime: Double
            enum CodingKeys: String, CodingKey { case otp; case remainingTime = "remaining_time" }
        }
        let deviceID = UUID().uuidString.lowercased()
        let (data, status) = try await post("/accounts/otp/get", body: Request(deviceID: deviceID))
        guard (200..<300).contains(status) else { throw URLError(.badServerResponse) }
        let response = try JSONDecoder().decode(Response.self, from: data)
        return DeviceAuthorization(code: response.otp.code, deviceID: deviceID,
                                   expiresAt: Date().addingTimeInterval(response.remainingTime))
    }

    func completeDeviceAuthorization(_ authorization: DeviceAuthorization) async throws -> Bool {
        struct Request: Encodable {
            let code: Int
            let deviceID: String
            enum CodingKeys: String, CodingKey { case code; case deviceID = "device_id" }
        }
        struct Response: Decodable { let token: String }
        guard let code = Int(authorization.code) else { throw URLError(.cannotParseResponse) }
        let (data, status) = try await post("/accounts/otp/login",
                                            body: Request(code: code, deviceID: authorization.deviceID))
        if status == 401 { return false }
        if status == 404 { throw URLError(.resourceUnavailable) }
        guard (200..<300).contains(status) else { throw URLError(.badServerResponse) }
        let value = try JSONDecoder().decode(Response.self, from: data).token
        guard storeSession(value) else { throw URLError(.cannotWriteToFile) }
        return true
    }

    func logout() {
        secrets.remove(tokenKey)
        sessionID = nil
        token = nil
    }

    func favorites<T: Decodable>(page: Int) async throws -> T {
        guard let token else { throw URLError(.userAuthenticationRequired) }
        guard let url = URL(string: "https://api.anilibria.app/api/v1/accounts/users/me/favorites/releases?page=\(page)&limit=50") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 { throw URLError(.userAuthenticationRequired) }
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func collectionIndex() async throws -> [Int: BookmarkCategory] {
        let data = try await collectionRequest(path: "ids")
        let entries = try JSONDecoder().decode([CollectionEntry].self, from: data)
        var result: [Int: BookmarkCategory] = [:]
        for entry in entries {
            result[entry.release] = BookmarkCategory.collections.first { $0.libertyType == entry.type }
        }
        return result
    }

    func collectionReleases(_ category: BookmarkCategory, page: Int) async throws -> FavoritesPage {
        guard let type = category.libertyType else { throw URLError(.badURL) }
        let data = try await collectionRequest(path: "releases?type_of_collection=\(type)&page=\(page)&limit=50")
        return try JSONDecoder().decode(FavoritesPage.self, from: data)
    }

    func setCollection(releaseID: Int, category: BookmarkCategory?) async throws {
        struct Item: Encodable {
            let release_id: Int
            let type_of_collection: String?
        }
        guard releaseID > 0, category != .favorites else { throw URLError(.badURL) }
        let body = try JSONEncoder().encode([Item(release_id: releaseID, type_of_collection: category?.libertyType)])
        _ = try await collectionRequest(path: "", method: category == nil ? "DELETE" : "POST", body: body)
    }

    private func collectionRequest(path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        guard let token else { throw URLError(.userAuthenticationRequired) }
        let current = sessionID
        let base = "https://api.anilibria.app/api/v1/accounts/users/me/collections"
        guard let url = URL(string: path.isEmpty ? base : base + "/" + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard sessionID == current else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if [401, 403].contains(http.statusCode) { throw URLError(.userAuthenticationRequired) }
        guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return data
    }

    func setFavorite(releaseID: Int, added: Bool) async throws {
        guard let token, releaseID > 0 else { throw URLError(.userAuthenticationRequired) }
        let current = sessionID
        var request = URLRequest(url: URL(string: "https://api.anilibria.app/api/v1/accounts/users/me/favorites")!)
        request.httpMethod = added ? "POST" : "DELETE"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode([["release_id": releaseID]])
        let (data, response) = try await session.data(for: request)
        guard sessionID == current else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if [401, 403].contains(http.statusCode) { throw URLError(.userAuthenticationRequired) }
        guard (200..<300).contains(http.statusCode),
              try JSONDecoder().decode([Int].self, from: data).contains(releaseID) == added else {
            throw URLError(.badServerResponse)
        }
    }

    private func post<Body: Encodable>(_ path: String, body: Body) async throws -> (Data, Int) {
        guard let url = URL(string: "https://api.anilibria.app/api/v1" + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http.statusCode)
    }

    private func storeSession(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        do { try secrets.save(Data(value.utf8), tokenKey) }
        catch { self.error = error.localizedDescription; return false }
        sessionID = secrets.identifier(tokenKey)
        token = value
        return true
    }
}

private struct CollectionEntry: Decodable {
    let release: Int
    let type: String

    enum CodingKeys: String, CodingKey { case release = "release_id", type = "type_of_collection" }

    init(from decoder: Decoder) throws {
        if var row = try? decoder.unkeyedContainer() {
            release = try row.decode(Int.self)
            type = try row.decode(String.self)
        } else {
            let row = try decoder.container(keyedBy: CodingKeys.self)
            release = try row.decode(Int.self, forKey: .release)
            type = try row.decode(String.self, forKey: .type)
        }
    }
}
