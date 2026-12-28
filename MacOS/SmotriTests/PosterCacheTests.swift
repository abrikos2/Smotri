import Foundation
import Testing
@testable import Smotri

@MainActor
struct PosterCacheTests {
    @Test func diskBytesIncludesIndexAndIgnoresFilesOutsideTheCache() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = folder.appending(path: "SmotriPosters")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: folder) }
        let cache = PosterCache(directory: directory)
        #expect(try await cache.diskBytes() == 0)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let unrelated = folder.appending(path: "history.json")
        try Data(count: 500).write(to: unrelated)
        let poster = directory.appending(path: "poster.img")
        try Data(count: 8192).write(to: poster)
        try Data(count: 100).write(to: directory.appending(path: "index.json"))
        #expect(try await cache.diskBytes() == 8292)
        try Data(count: 60).write(to: poster)
        #expect(try await cache.diskBytes() == 160)
        try await cache.clear()
        #expect(try await cache.diskBytes() == 0)
        #expect(manager.fileExists(atPath: unrelated.path))
    }

    @Test func removesOnlyPostersUnusedForThirtyDays() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let oldURL = try #require(URL(string: "https://example.test/old.png"))
        let newURL = try #require(URL(string: "https://example.test/new.png"))
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jAj0AAAAASUVORK5CYII="))
        let cache = PosterCache(directory: directory) { url in
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (png, response)
        }
        #expect(await cache.data(for: PosterReference(url: oldURL, aniLibertyURL: oldURL, shikimoriID: 1)) == png)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let oldFile = try #require(files.first { $0.pathExtension == "img" })
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-31 * 86_400)], ofItemAtPath: oldFile.path)
        #expect(await cache.data(for: PosterReference(url: newURL, aniLibertyURL: newURL, shikimoriID: 2)) == png)
        await cache.trimUnused(now: now)

        #expect(!FileManager.default.fileExists(atPath: oldFile.path))
        #expect(await cache.data(for: PosterReference(url: nil, shikimoriID: 1)) == nil)
        #expect(await cache.data(for: PosterReference(url: nil, shikimoriID: 2)) == png)
    }

    @Test func keepsAniLibertyPosterAcrossCacheInstancesAndClearsItOnRequest() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let native = try #require(URL(string: "https://example.test/aniliberty.png"))
        let external = try #require(URL(string: "https://example.test/yummy.png"))
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jAj0AAAAASUVORK5CYII="))
        let fallback = png + Data([1])
        let first = PosterCache(directory: directory) { url in
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (png, response)
        }
        let ani = PosterReference(url: native, aniLibertyURL: native, title: "Восхождение в тени! 2", year: 2023, shikimoriID: 1)
        #expect(await first.data(for: ani) == png)

        let reopened = PosterCache(directory: directory) { url in
            guard url == external else { throw URLError(.notConnectedToInternet) }
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (fallback, response)
        }
        let sameTitle = PosterReference(url: external, title: "Восхождение в тени! 2", year: 2023, shikimoriID: 1)
        #expect(await reopened.data(for: sameTitle) == png)
        let conflictingTitle = PosterReference(url: external, title: "Восхождение в тени! 2", year: 2023, shikimoriID: 2)
        #expect(await reopened.data(for: conflictingTitle) == fallback)
        let otherSeason = PosterReference(url: external, title: "Восхождение в тени!", year: 2022)
        #expect(await reopened.data(for: otherSeason) == fallback)
        try await reopened.clear()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(await reopened.data(for: sameTitle) == fallback)

        let offline = PosterCache(directory: directory) { _ in throw URLError(.notConnectedToInternet) }
        #expect(await offline.data(for: sameTitle) == fallback)
    }
}

extension PosterCacheTests {
    @Test func historyUsesAnotherProviderIfFirstPosterFails() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jAj0AAAAASUVORK5CYII="))
        let cache = PosterCache(directory: directory) { url in
            guard url.path == "/backup" else { throw URLError(.badServerResponse) }
            return (png, try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        func row(_ id: Int, _ path: String) -> WatchProgress {
            WatchProgress(releaseID: id, title: "Тест", poster: "https://example.test/" + path,
                          episodeID: "1", episodeNumber: 1, position: 15, duration: 100,
                          completedEpisodeIDs: [], updatedAt: .now)
        }
        let title = WatchHistoryTitle(records: [row(-1, "broken"), row(-2, "backup")])
        #expect(await cache.data(for: FeedTitle(history: title).poster) == png)
    }
}
