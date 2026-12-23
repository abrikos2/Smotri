import Foundation
import Security

/// Each successful login gets a fresh identifier. Queued writes refer to this
/// identifier, never to the credential, and cannot follow a change of account.
@MainActor
final class AccountSecrets {
    struct Backend {
        var read: (String) -> Data?
        var add: (String, Data) -> Bool
        var remove: (String) -> Void

        static func keychain(service: String) -> Self {
            func query(_ id: String) -> [String: Any] {
                [kSecClass as String: kSecClassGenericPassword,
                 kSecAttrService as String: service, kSecAttrAccount as String: id]
            }
            return Self(read: { id in
                var request = query(id)
                request[kSecReturnData as String] = true
                request[kSecMatchLimit as String] = kSecMatchLimitOne
                var result: CFTypeRef?
                guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess else { return nil }
                return result as? Data
            }, add: { id, data in
                var request = query(id)
                request[kSecValueData as String] = data
                return SecItemAdd(request as CFDictionary, nil) == errSecSuccess
            }, remove: { id in
                SecItemDelete(query(id) as CFDictionary)
            })
        }
    }

    static let shared: AccountSecrets = {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return AccountSecrets(defaults: UserDefaults(suiteName: "Smotri.Tests." + UUID().uuidString)!,
                                  backend: .keychain(service: "Smotri.Tests"))
        }
        return AccountSecrets(defaults: .standard, backend: .keychain(service: "Smotri.Accounts.v3"))
    }()
    let defaults: UserDefaults
    private let backend: Backend

    init(defaults: UserDefaults, backend: Backend) {
        self.defaults = defaults
        self.backend = backend
    }

    func identifier(_ key: String) -> String? {
        defaults.object(forKey: key) == nil ? defaults.string(forKey: key + ".keychainID") : nil
    }

    func data(_ key: String) -> Data? {
        // An older version of Smotri can write a new session to preferences.
        if let legacy = defaults.data(forKey: key) ?? defaults.string(forKey: key).map({ Data($0.utf8) }) {
            try? save(legacy, key)
            return legacy
        }
        return identifier(key).flatMap(backend.read)
    }

    func string(_ key: String) -> String? {
        data(key).flatMap { String(data: $0, encoding: .utf8) }
    }

    func save(_ data: Data, _ key: String) throws {
        let id = key + "." + UUID().uuidString
        let previous = defaults.string(forKey: key + ".keychainID")
        guard !data.isEmpty, backend.add(id, data) else { throw StorageError.unavailable }
        guard backend.read(id) == data else {
            backend.remove(id)
            throw StorageError.unavailable
        }
        defaults.set(id, forKey: key + ".keychainID")
        defaults.removeObject(forKey: key)
        if let previous { backend.remove(previous) }
    }

    func remove(_ key: String) {
        let id = identifier(key)
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: key + ".keychainID")
        if let id { backend.remove(id) }
    }

    enum StorageError: LocalizedError {
        case unavailable
        var errorDescription: String? { "Не удалось сохранить данные входа. Проверьте доступ Smotri к Связке ключей." }
    }
}

/// Authenticated requests and application keys never follow a redirect to
/// another origin. Do not retain account responses in the shared URL cache.
final class AccountRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let session = URLSession(configuration: .ephemeral, delegate: AccountRedirects(), delegateQueue: nil)
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
