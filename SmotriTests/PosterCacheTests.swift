import Foundation
import Testing
@testable import Smotri

@MainActor
struct PosterCacheTests {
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
