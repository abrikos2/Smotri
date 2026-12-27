import Foundation
import Testing
@testable import Smotri

@MainActor
struct AccountSecretTests {
    private let suite = UUID().uuidString
    private var folder: URL { URL.temporaryDirectory.appending(path: suite) }
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private var store: AccountSecrets { AccountSecrets(defaults: defaults, directory: folder) }

    private func clean() {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func yummyUsesPublicKeyOnFirstRunAndAfterReset() throws {
        defer { clean() }
        let service = YummyAnime(secrets: store, session: .shared)
        #expect(service.hasKey && service.usesPublicKey && !service.isSignedIn)
        try service.saveKey("custom")
        #expect(!YummyAnime(secrets: store, session: .shared).usesPublicKey)
        try service.deleteKey()
        #expect(service.usesPublicKey)
    }

    @Test func verifyBeforeDeletingOrReplacing() throws {
        defer { clean() }
        let secrets = store
        defaults.set("old", forKey: "token")
        try Data("blocked".utf8).write(to: folder)
        #expect(secrets.string("token") == "old")
        #expect(defaults.string(forKey: "token") == "old")
        try FileManager.default.removeItem(at: folder)
        #expect(secrets.string("token") == "old")
        #expect(defaults.object(forKey: "token") == nil)
        let old = try #require(secrets.identifier("token"))
        #expect(throws: AccountSecrets.StorageError.self) { try secrets.save(Data(), "token") }
        #expect(secrets.identifier("token") == old)
        #expect(secrets.string("token") == "old")
        try secrets.save(Data("new".utf8), "token")
        #expect(secrets.identifier("token") != old)
        #expect(store.string("token") == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["token.plist"])
        secrets.remove("token")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(store.string("token") == nil)
    }

    @Test func localFileRoundTripAndPermissions() throws {
        defer { clean() }
        let data = Data(UUID().uuidString.utf8)
        defaults.set(data, forKey: "cookie")
        #expect(store.data("cookie") == data)
        #expect(defaults.object(forKey: "cookie") == nil)
        let id = try #require(store.identifier("cookie"))
        let path = folder.appending(path: "cookie.plist")
        let manager = FileManager.default
        #expect(try manager.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)
        #expect(try manager.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int == 0o600)
        #expect(store.data("cookie") == data)
        #expect(store.identifier("cookie") == id)
        #expect(throws: AccountSecrets.StorageError.self) { try store.save(data, "../outside") }
        let old = try Data(contentsOf: path)
        store.remove("cookie")
        #expect(!manager.fileExists(atPath: path.path))
        try old.write(to: path)
        #expect(store.data("cookie") == nil)
        try store.save(data, "cookie")
        #expect(store.identifier("cookie") != id)
        #expect(store.data("cookie") == data)
    }
}
