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
            struct OTP: Decodable { let code: String }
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
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 { throw URLError(.userAuthenticationRequired) }
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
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
        do { try secrets.save(Data(value.utf8), tokenKey) }
        catch { self.error = error.localizedDescription; return false }
        sessionID = secrets.identifier(tokenKey)
        token = value
        return true
    }
}
