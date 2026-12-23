import Foundation
import Testing
@testable import Smotri

private final class HistoryProtocol: URLProtocol, @unchecked Sendable {
    struct Request: Sendable {
        let path: String
        let method: String
        let body: Data
        let authenticated: Bool
    }
    nonisolated(unsafe) static var respond: @Sendable (Request) throws -> (Int, String) = { _ in throw URLError(.badURL) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 8192)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                guard read > 0 else { break }
                data.append(contentsOf: buffer.prefix(read))
            }
        }
        let url = request.url!
        do {
            let item = Request(path: url.path + (url.query.map { "?" + $0 } ?? ""),
                               method: request.httpMethod ?? "", body: data,
                               authenticated: request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            let (code, response) = try Self.respond(item)
            let http = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(response.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

@Suite(.serialized) @MainActor
struct HistoryNetworkTests {
    private let suite = UUID().uuidString
    private var directory: URL { URL.temporaryDirectory.appending(path: suite) }
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private func fixture() throws -> HistoryAccounts {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HistoryProtocol.self]
        let session = URLSession(configuration: config)
        let secrets = AccountSecrets(defaults: defaults, directory: directory)
        for key in ["account.yummy.user-token.v2", "account.yummy.application-key.v2", "account.aniliberty.token.v2"] {
            try secrets.save(Data("fixture".utf8), key)
        }
        let cookie = try #require(HTTPCookie(properties: [.name: "REMEMBERME", .value: "fixture", .domain: "animego.me",
                                                          .path: "/", .expires: Date().addingTimeInterval(3600)]))
        #expect(AnimeGoSessionStore(secrets: secrets).save(cookie))
        return HistoryAccounts(liberty: .init(secrets: secrets, session: session),
                               yummy: .init(secrets: secrets, session: session),
                               anime: .init(secrets: secrets, session: session))
    }

    private func option(_ id: String) -> PlaybackOption {
        PlaybackOption(id: id, source: "Тест", label: "Студия",
                       location: .direct(URL(string: "https://example.test/stream")!))
    }

    @Test func allPagesOverlapAndRepeat() async throws {
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let service = try fixture().yummy
        HistoryProtocol.respond = { request in
            #expect(request.method == "GET" && request.authenticated)
            #expect(request.path.hasPrefix("/video/watch-history?limit=100&offset="))
            let offset = Int(request.path.split(separator: "=").last!)!
            #expect(offset <= 200)
            let start = offset == 0 ? 1 : 100
            let rows = (start..<(start + 100)).map {
                #"{"anime_id":\#($0),"title":"Test","ep_title":"3","date":1700000000,"duration":600,"end_time":590}"#
            }
            return (200, #"{"response":["# + rows.joined(separator: ",") + "]}")
        }
        let rows = try await service.watchHistory()
        #expect(rows.count == 199)
        #expect(Set(rows.map(\.releaseID)).count == 199)
    }

    @Test func expiredSessionAndChangedAccount() async throws {
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let service = try fixture().yummy
        HistoryProtocol.respond = { _ in (401, "{}") }
        do { _ = try await service.watchHistory(); Issue.record("Expected an authorization failure") }
        catch { #expect((error as? URLError)?.code == .userAuthenticationRequired) }
        HistoryProtocol.respond = { _ in
            Thread.sleep(forTimeInterval: 0.1)
            return (200, #"{"response":[]}"#)
        }
        let load = Task { try await service.watchHistory() }
        try await Task.sleep(for: .milliseconds(20))
        try service.logout()
        do { _ = try await load.value; Issue.record("Previous account result reused") }
        catch { #expect(error is CancellationError) }
    }

    @Test func eachSelectedProviderOwnsItsRequest() async throws {
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let accounts = try fixture()
        let box = HistoryOutbox(accounts: accounts, defaults: defaults)
        let uuid = UUID().uuidString
        let requests = NSLock()
        nonisolated(unsafe) var received = Set<String>()
        HistoryProtocol.respond = { request in
            let json = try JSONSerialization.jsonObject(with: request.body)
            let values = (json as? [[String: Any]])?.first ?? (json as? [String: Any]) ?? [:]
            requests.withLock { _ = received.insert(request.path) }
            switch request.path {
            case "/api/v1/accounts/users/me/views/timecodes":
                #expect(request.authenticated && request.method == "POST")
                #expect(values["release_episode_id"] as? String == uuid)
                #expect(values["time"] as? Int == 44 && values["is_watched"] as? Bool == false)
            case "/video/progress":
                #expect(request.method == "POST")
                #expect(values["animeId"] as? Int == 27 && values["episodeId"] as? Int == 23)
                #expect(values["translationId"] as? Int == 3 && values["currentTime"] as? Int == 44)
            case "/video/18":
                #expect(request.authenticated && request.method == "PUT")
                #expect(values["duration"] as? Int == 900 && values["time"] as? Int == 44)
            default: Issue.record("Unexpected route")
            }
            return (200, #"{"response":true}"#)
        }
        var anime = option("animego:27:1")
        anime.remoteEpisode = 23
        anime.remoteTranslation = 3
        for item in [anime, option("yummy:18"), option("aniliberty:\(uuid):720p")] {
            box.enqueue(item, releaseID: 55, episodeID: "one", seconds: 44, duration: 900, watched: false)
            await box.waitForWrites(item.providerID)
        }
        #expect(requests.withLock { received.count } == 3)
        #expect(box.pending.isEmpty)
    }

    @Test func offlineSeekReplacesPendingAndRelaunchResumesOnlyCurrentSession() async throws {
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let accounts = try fixture()
        let box = HistoryOutbox(accounts: accounts, defaults: defaults)
        HistoryProtocol.respond = { _ in throw URLError(.notConnectedToInternet) }
        let item = option("yummy:42")
        let start = Date()
        for (second, offset) in [(150, 0), (12, 1), (12, 2), (230, -1)] {
            box.enqueue(item, releaseID: 2, episodeID: "two", seconds: Double(second), duration: 1200, watched: false,
                        now: start.addingTimeInterval(Double(offset)))
            await box.waitForWrites(.yummy)
        }
        #expect(box.pending.map(\.seconds) == [12])
        let relaunched = HistoryOutbox(accounts: accounts, defaults: defaults)
        HistoryProtocol.respond = { request in
            let body = try JSONSerialization.jsonObject(with: request.body) as? [String: Int]
            #expect(body?["time"] == 12)
            return (200, #"{"response":true}"#)
        }
        relaunched.reconcile(.yummy, remote: [])
        await relaunched.waitForWrites(.yummy)
        #expect(relaunched.pending.isEmpty)
        HistoryProtocol.respond = { _ in Issue.record("Logged out account sent progress"); return (403, "{}") }
        try accounts.yummy.logout()
        box.retry(.yummy)
        await box.waitForWrites(.yummy)
        #expect(box.pending.isEmpty)
    }

    @Test func switchingAccountsRemovesRemoteOnlyRowsAndRestoresLocalData() throws {
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let accounts = try fixture()
        let history = WatchHistory(defaults: defaults, accounts: accounts)
        let local = WatchProgress(releaseID: 8, title: "Test", episodeID: "one", episodeNumber: 1,
                                  position: 22, duration: 500, completedEpisodeIDs: [], updatedAt: .now)
        history.save(local)
        var remote = local
        remote.position = 180
        remote.updatedAt = local.updatedAt.addingTimeInterval(10)
        let extra = WatchProgress(releaseID: 9, title: "Remote", episodeID: "one", episodeNumber: 1,
                                  position: 20, duration: 500, completedEpisodeIDs: [], updatedAt: .now)
        history.mergeRemote([remote, extra], session: accounts.liberty.sessionID)
        #expect(history.progress(for: 8)?.position == 180)
        #expect(history.entries.count == 2)
        accounts.liberty.logout()
        let reopened = WatchHistory(defaults: defaults, accounts: accounts)
        #expect(reopened.entries.count == 1)
        #expect(reopened.progress(for: 8)?.position == 22)
    }

    @Test func newerServerProgressCancelsOfflineWrite() async throws {
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let accounts = try fixture()
        let box = HistoryOutbox(accounts: accounts, defaults: defaults)
        let uuid = UUID().uuidString
        let date = Date()
        HistoryProtocol.respond = { _ in throw URLError(.networkConnectionLost) }
        box.enqueue(option("aniliberty:\(uuid):720p"), releaseID: -1, episodeID: "1", seconds: 42, duration: 700, watched: false, now: date)
        await box.waitForWrites(.aniLiberty)
        #expect(box.pending.count == 1)
        let remote = WatchProgress(releaseID: 15, title: "Test", episodeID: uuid, episodeNumber: 1,
                                   position: 70, duration: 700, completedEpisodeIDs: [], updatedAt: date.addingTimeInterval(30))
        HistoryProtocol.respond = { _ in Issue.record("Replayed stale position"); return (200, "{}") }
        box.reconcile(.aniLiberty, remote: [remote])
        await box.waitForWrites(.aniLiberty)
        #expect(box.pending.isEmpty)
    }
}
