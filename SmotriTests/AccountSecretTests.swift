import Foundation
import Testing
@testable import Smotri

@MainActor
final class TestKeychain {
    var values: [String: Data] = [:]
    var corruptRead = false
    var backend: AccountSecrets.Backend {
        .init(read: { self.corruptRead ? Data() : self.values[$0] },
              add: { self.values[$0] = $1; return true },
              remove: { self.values[$0] = nil })
    }
}

@MainActor
struct AccountSecretTests {
    @Test func verifyBeforeDeletingOrReplacing() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TestKeychain()
        let secrets = AccountSecrets(defaults: defaults, backend: store.backend)
        defaults.set("old", forKey: "token")
        store.corruptRead = true
        #expect(secrets.string("token") == "old")
        #expect(defaults.string(forKey: "token") == "old")
        #expect(store.values.isEmpty)
        store.corruptRead = false
        #expect(secrets.string("token") == "old")
        #expect(defaults.object(forKey: "token") == nil)
        let old = secrets.identifier("token")
        store.corruptRead = true
        #expect(throws: AccountSecrets.StorageError.self) { try secrets.save(Data("new".utf8), "token") }
        store.corruptRead = false
        #expect(secrets.identifier("token") == old)
        #expect(secrets.string("token") == "old")
        try secrets.save(Data("new".utf8), "token")
        #expect(secrets.identifier("token") != old)
        #expect(store.values.count == 1)
        secrets.remove("token")
        #expect(store.values.isEmpty)
        #expect(secrets.string("token") == nil)
    }

    @Test func temporaryKeychainRoundTrip() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let backend = AccountSecrets.Backend.keychain(service: "Smotri.Tests." + suite)
        let secrets = AccountSecrets(defaults: defaults, backend: backend)
        defer { secrets.remove("cookie"); defaults.removePersistentDomain(forName: suite) }
        let data = Data(UUID().uuidString.utf8)
        defaults.set(data, forKey: "cookie")
        #expect(secrets.data("cookie") == data)
        #expect(defaults.object(forKey: "cookie") == nil)
        let id = try #require(secrets.identifier("cookie"))
        #expect(AccountSecrets(defaults: defaults, backend: backend).data("cookie") == data)
        secrets.remove("cookie")
        #expect(backend.read(id) == nil)
    }
}
