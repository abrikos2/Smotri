import Darwin
import Foundation

/// A login has its own identifier so queued progress cannot follow an account change.
/// Each record contains one token, application key or session cookie. Never a password.
@MainActor
final class AccountSecrets {
    private struct Record: Codable, Equatable {
        let id: String
        let payload: Data
    }

    static var accountDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Smotri/Accounts", directoryHint: .isDirectory)
    }

    static let shared: AccountSecrets = {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            let suite = "Smotri.Tests." + UUID().uuidString
            return AccountSecrets(defaults: UserDefaults(suiteName: suite)!,
                                  directory: URL.temporaryDirectory.appending(path: suite))
        }
        return AccountSecrets(defaults: .standard, directory: accountDirectory)
    }()

    private let defaults: UserDefaults
    private let directory: URL
    private let files = FileManager.default

    init(defaults: UserDefaults, directory: URL) {
        self.defaults = defaults
        self.directory = directory
    }

    private func url(_ key: String) -> URL? {
        guard key.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.-]*/) != nil else { return nil }
        return directory.appending(path: key + ".plist")
    }

    private func read(_ url: URL) -> Record? {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({
            $0.isRegularFile == true && $0.isSymbolicLink != true
        }) == true, let data = try? Data(contentsOf: url),
              let record = try? PropertyListDecoder().decode(Record.self, from: data),
              !record.id.isEmpty, !record.payload.isEmpty else { return nil }
        return record
    }

    func identifier(_ key: String) -> String? {
        guard defaults.object(forKey: key) == nil, !defaults.bool(forKey: key + ".signedOut"), let path = url(key) else { return nil }
        return read(path)?.id
    }

    func data(_ key: String) -> Data? {
        guard let path = url(key) else { return nil }
        // Older installations can have a session in preferences. Retain the original
        // until the new private file has been written and verified.
        if let legacy = defaults.data(forKey: key) ?? defaults.string(forKey: key).map({ Data($0.utf8) }),
           !legacy.isEmpty {
            try? save(legacy, key)
            return legacy
        }
        guard !defaults.bool(forKey: key + ".signedOut") else { return nil }
        return read(path)?.payload
    }

    func string(_ key: String) -> String? {
        data(key).flatMap { String(data: $0, encoding: .utf8) }
    }

    func save(_ data: Data, _ key: String) throws {
        guard !data.isEmpty, let target = url(key) else { throw StorageError.unavailable }
        let record = Record(id: key + "." + UUID().uuidString, payload: data)
        let temporary = directory.appending(path: "." + UUID().uuidString)
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { throw StorageError.unavailable }
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let encoded = try PropertyListEncoder().encode(record)
            defer { try? files.removeItem(at: temporary) }
            try encoded.write(to: temporary, options: .withoutOverwriting)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            guard read(temporary) == record,
                  rename(temporary.path, target.path) == 0 else { throw StorageError.unavailable }
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: key + ".signedOut")
        } catch { throw StorageError.unavailable }
    }

    func remove(_ key: String) {
        guard let target = url(key) else { return }
        defaults.set(true, forKey: key + ".signedOut")
        defaults.removeObject(forKey: key)
        try? files.removeItem(at: target)
    }

    enum StorageError: LocalizedError {
        case unavailable
        var errorDescription: String? { "Не удалось записать сессию в папку данных Smotri." }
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
