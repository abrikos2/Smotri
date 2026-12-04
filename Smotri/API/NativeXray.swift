import Foundation
import Combine
import Security
import AppKit
import Darwin

/// Only fixed, safe status messages are surfaced to the UI.
enum NativeXrayError: LocalizedError {
    case invalidLink, missingLink, missingBinary, invalidBinary, noServers, tooLarge
    case http(Int), keychain(OSStatus), portBusy, launchFailed, notReady
    var errorDescription: String? {
        switch self {
        case .invalidLink: return "Нужна обычная HTTPS-ссылка подписки."
        case .missingLink: return "Сохрани ссылку подписки."
        case .missingBinary: return "Импортируй установленный бинарник Xray."
        case .invalidBinary: return "Выбранный файл не является подходящим бинарником Xray."
        case .noServers: return "Нет подходящих именованных серверов VLESS TCP REALITY."
        case .tooLarge: return "Ответ подписки превышает допустимый размер."
        case .http(let code): return "Сервер подписки: HTTP \(code)."
        case .keychain(let code): return "Keychain: \(code)."
        case .portBusy: return "Порт 17809 занят. Останови ранее запущенный помощник."
        case .launchFailed: return "Не удалось запустить ядро Xray. Проверь бинарник и подпись приложения."
        case .notReady: return "Xray не открыл локальный порт или завершился."
        }
    }
}

enum NativeXrayConfig {
    static let port: UInt16 = 17809
    static let maxBytes = 4 * 1024 * 1024
    static let domains = [
        "full:api.anilibria.app", "full:api.yani.tv", "domain:yani.tv",
        "domain:yummyani.me", "domain:animego.org", "domain:animego.me",
        "domain:aniboom.one", "domain:aniboom.tv", "full:plapi.cdnvideohub.com",
        "domain:vkuser.net", "domain:okcdn.ru"
    ]
    static func subscriptionURL(_ raw: String) throws -> URL {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 8192, let parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let url = parts.url else { throw NativeXrayError.invalidLink }
        return url
    }
    static func permitsName(_ name: String) -> Bool {
        let key = name.lowercased().replacingOccurrences(of: "ё", with: "е")
            .filter { $0.isLetter || $0.isNumber }
        let excluded = ["белыйсписок", "белыесписки", "белыхсписков", "белогосписка",
                        "whitelist", "allowlist", "осталосьтрафика", "remainingtraffic",
                        "автовыбор", "автоматическийвыбор", "autoselect", "automaticselection", "autoselection"]
        return !key.isEmpty && !excluded.contains { key.contains($0) }
    }
    private static func node(host: String, port: Int, id: String, encryption: String,
                             flow: String?, reality: [String: String]) -> [String: Any]? {
        guard !host.isEmpty, (1...65535).contains(port), let uuid = UUID(uuidString: id),
              ["serverName", "fingerprint", "password"].allSatisfy({ !(reality[$0] ?? "").isEmpty }) else { return nil }
        var user = ["id": uuid.uuidString.lowercased(), "encryption": encryption]
        if let flow, !flow.isEmpty { user["flow"] = flow }
        return ["protocol": "vless", "settings": ["vnext": [["address": host, "port": port, "users": [user]]]],
                "streamSettings": ["network": "raw", "security": "reality", "realitySettings": reality]]
    }
    private static func uriNode(_ line: String) -> [String: Any]? {
        guard let parts = URLComponents(string: line), parts.scheme?.lowercased() == "vless",
              let host = parts.host, let port = parts.port, let id = parts.user, parts.password == nil,
              permitsName(parts.fragment ?? "") else { return nil }
        var params: [String: String] = [:]
        for item in parts.queryItems ?? [] { params[item.name] = item.value ?? "" }
        guard ["tcp", "raw"].contains((params["type"] ?? "tcp").lowercased()),
              params["security"] == "reality", (params["headerType"] ?? "none") == "none" else { return nil }
        return node(host: host, port: port, id: id, encryption: params["encryption"] ?? "none",
                    flow: params["flow"], reality: ["serverName": params["sni"] ?? "",
                    "fingerprint": params["fp"] ?? "", "password": params["pbk"] ?? "",
                    "shortId": params["sid"] ?? "", "spiderX": params["spx"] ?? ""])
    }
    private static func profileName(_ object: [String: Any]) -> String {
        for key in ["remarks", "name", "ps", "title"] {
            if let value = object[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return value }
        }
        return ""
    }
    private static func profiles(_ object: Any, depth: Int = 0) -> [[String: Any]] {
        guard depth < 8 else { return [] }
        if let list = object as? [Any] { return list.compactMap { $0 as? [String: Any] } }
        guard let dictionary = object as? [String: Any] else { return [] }
        for key in ["configs", "profiles", "servers", "data"] {
            if let list = dictionary[key] as? [Any] { return profiles(list, depth: depth + 1) }
            if let nested = dictionary[key] as? [String: Any],
               ["configs", "profiles", "servers"].contains(where: { nested[$0] is [Any] }) {
                return profiles(nested, depth: depth + 1)
            }
        }
        return [dictionary]
    }
    private static func jsonNode(_ profile: [String: Any]) -> [String: Any]? {
        guard permitsName(profileName(profile)) else { return nil }
        let inner = profile["config"] as? [String: Any] ?? profile
        if !profileName(inner).isEmpty && !permitsName(profileName(inner)) { return nil }
        guard let outs = inner["outbounds"] as? [[String: Any]] else { return nil }
        let candidates = outs.filter { ($0["protocol"] as? String) == "vless" }
        guard candidates.count == 1, let out = candidates.first,
              let stream = out["streamSettings"] as? [String: Any],
              ["tcp", "raw"].contains(stream["network"] as? String ?? "tcp"),
              stream["security"] as? String == "reality",
              let reality = stream["realitySettings"] as? [String: Any],
              let settings = out["settings"] as? [String: Any],
              let nodes = settings["vnext"] as? [[String: Any]], nodes.count == 1,
              let server = nodes.first, let host = server["address"] as? String,
              let port = server["port"] as? Int,
              let users = server["users"] as? [[String: Any]], users.count == 1,
              let user = users.first, let id = user["id"] as? String else { return nil }
        if let tag = out["tag"] as? String, !tag.isEmpty, !permitsName(tag) { return nil }
        var fields = ["serverName": reality["serverName"] as? String ?? "",
                      "fingerprint": reality["fingerprint"] as? String ?? "",
                      "password": reality["password"] as? String ?? reality["publicKey"] as? String ?? ""]
        for key in ["shortId", "spiderX", "mldsa65Verify"] {
            if let value = reality[key] as? String { fields[key] = value }
        }
        return node(host: host, port: port, id: id, encryption: user["encryption"] as? String ?? "none",
                    flow: user["flow"] as? String, reality: fields)
    }
    static func parse(_ data: Data) throws -> [[String: Any]] {
        guard data.count <= maxBytes else { throw NativeXrayError.tooLarge }
        guard var text = String(data: data, encoding: .utf8) else { throw NativeXrayError.noServers }
        text = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        if !text.hasPrefix("{"), !text.hasPrefix("["), !text.contains("://") {
            var compact = text.filter { !$0.isWhitespace }.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            compact += String(repeating: "=", count: (4 - compact.count % 4) % 4)
            guard let decoded = Data(base64Encoded: compact), let value = String(data: decoded, encoding: .utf8) else { throw NativeXrayError.noServers }
            text = value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        }
        let nodes: [[String: Any]]
        if text.hasPrefix("[") || text.hasPrefix("{") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { throw NativeXrayError.noServers }
            nodes = profiles(object).compactMap(jsonNode)
        } else {
            nodes = text.split(whereSeparator: \.isNewline).compactMap {
                uriNode(String($0).trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        var seen = Set<Data>()
        let unique = nodes.filter { value in
            guard let key = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return false }
            return seen.insert(key).inserted
        }
        guard !unique.isEmpty else { throw NativeXrayError.noServers }
        return unique
    }
    static func make(_ nodes: [[String: Any]]) throws -> Data {
        guard !nodes.isEmpty else { throw NativeXrayError.noServers }
        var outbounds: [[String: Any]] = [["protocol": "blackhole", "tag": "blocked"]]
        for (index, node) in nodes.enumerated() {
            var value = node
            value["tag"] = "node-\(index)"
            outbounds.append(value)
        }
        let config: [String: Any] = [
            "log": ["loglevel": "none"],
            "inbounds": [["listen": "127.0.0.1", "port": Int(port), "protocol": "http", "tag": "smotri-local", "settings": [:]]],
            "outbounds": outbounds,
            "observatory": ["subjectSelector": ["node-"], "probeUrl": "https://www.google.com/generate_204", "probeInterval": "30s", "enableConcurrency": true],
            "routing": ["rules": [
                ["type": "field", "inboundTag": ["smotri-local"], "domain": domains, "balancerTag": "auto"],
                ["type": "field", "inboundTag": ["smotri-local"], "outboundTag": "blocked"]],
                "balancers": [["tag": "auto", "selector": ["node-"], "fallbackTag": "blocked", "strategy": ["type": "leastPing"]]]]
        ]
        return try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
    }
}

/// Keep subscription credentials in Keychain, not UserDefaults, argv or Git.
enum NativeXraySecret {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Smotri") + ".xray",
         kSecAttrAccount as String: "subscription"]
    }
    static func load() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NativeXrayError.keychain(status) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else { throw NativeXrayError.invalidLink }
        return value
    }
    static func save(_ link: String) throws {
        let url = try NativeXrayConfig.subscriptionURL(link)
        let data = Data(url.absoluteString.utf8)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var entry = query
            entry[kSecValueData as String] = data
            let result = SecItemAdd(entry as CFDictionary, nil)
            guard result == errSecSuccess else { throw NativeXrayError.keychain(result) }
        } else if status != errSecSuccess { throw NativeXrayError.keychain(status) }
    }
    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw NativeXrayError.keychain(status) }
    }
}

private final class SubscriptionRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let old = response.url, let new = request.url, new.scheme?.lowercased() == "https",
              new.user == nil, new.password == nil,
              old.host?.lowercased() == new.host?.lowercased(),
              (old.port ?? 443) == (new.port ?? 443) else { completionHandler(nil); return }
        completionHandler(request)
    }
}

@MainActor
final class ManagedXray: ObservableObject {
    static let shared = ManagedXray()
    @Published private(set) var status = "Xray остановлен"
    @Published private(set) var ready = false
    @Published private(set) var hasSubscription = false
    @Published private(set) var hasBinary = false
    private var process: Process?
    private var startup: Task<Void, Never>?
    private var generation = UUID()
    private init() {}

    private var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Smotri-Xray", isDirectory: true)
    }
    private var binary: URL { directory.appendingPathComponent("xray") }
    private var enabled: Bool { HappProxySettings.enabled && HappProxySettings.usesStandaloneXray }

    func refresh() {
        hasBinary = FileManager.default.isExecutableFile(atPath: binary.path)
        do { hasSubscription = try NativeXraySecret.load() != nil }
        catch { hasSubscription = false; status = safeMessage(error) }
    }

    /// The sandbox cannot execute a file in Homebrew's external location.
    /// Import an explicitly selected existing Mach-O into the private container.
    func importBinary() {
        let panel = NSOpenPanel()
        panel.title = "Выбери установленный Xray"
        panel.message = "Выбирай только доверенное ядро Xray, например из Homebrew."
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true)
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        do {
            let accessed = selected.startAccessingSecurityScopedResource()
            defer { if accessed { selected.stopAccessingSecurityScopedResource() } }
            guard selected.lastPathComponent == "xray" else { throw NativeXrayError.invalidBinary }
            let values = try selected.resourceValues(forKeys: [.fileSizeKey])
            guard let size = values.fileSize, size > 4, size <= 100 * 1024 * 1024 else { throw NativeXrayError.invalidBinary }
            let data = try Data(contentsOf: selected)
            let magic = Array(data.prefix(4))
            guard [[UInt8](arrayLiteral: 0xcf, 0xfa, 0xed, 0xfe), [0xfe, 0xed, 0xfa, 0xcf],
                   [0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf]].contains(magic) else { throw NativeXrayError.invalidBinary }
            stop()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: binary, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
            refresh()
            synchronize()
        } catch { status = safeMessage(error) }
    }

    func saveSubscription(_ link: String) {
        do {
            try NativeXraySecret.save(link)
            restart()
        } catch { status = safeMessage(error) }
    }
    func forgetSubscription() {
        stop()
        do { try NativeXraySecret.remove(); refresh() }
        catch { status = safeMessage(error) }
    }
    func restart() { stop(); synchronize() }
    private var startupError: NativeXrayError?

    func synchronize() {
        guard enabled else { stop(); return }
        if startup != nil || (process?.isRunning == true && ready) { return }
        refresh()
        startupError = nil
        guard hasBinary else { status = NativeXrayError.missingBinary.localizedDescription; return }
        guard hasSubscription else { status = NativeXrayError.missingLink.localizedDescription; return }
        let token = UUID()
        generation = token
        status = "Загрузка подписки…"
        startup = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == token { self.startup = nil } }
            do {
                guard let link = try NativeXraySecret.load() else { throw NativeXrayError.missingLink }
                let url = try NativeXrayConfig.subscriptionURL(link)
                let data = try await self.download(url)
                try Task.checkCancellation()
                guard self.generation == token, self.enabled else { return }
                let nodes = try NativeXrayConfig.parse(data)
                let config = try NativeXrayConfig.make(nodes)
                self.status = "Запуск Xray…"
                try self.launch(config)
                for _ in 0..<80 {
                    try Task.checkCancellation()
                    guard self.generation == token, self.process?.isRunning == true else { throw NativeXrayError.notReady }
                    if Self.portProbe(bind: false) {
                        self.ready = true
                        self.status = "Xray запущен · серверов: \(nodes.count) · 127.0.0.1:17809"
                        return
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                throw NativeXrayError.notReady
            } catch {
                guard self.generation == token else { return }
                self.stopProcess()
                self.ready = false
                self.startupError = error as? NativeXrayError
                self.status = self.safeMessage(error)
            }
        }
    }
    func ensureReady() async throws {
        guard enabled else { throw NativeXrayError.notReady }
        synchronize()
        if let startup { await startup.value }
        try Task.checkCancellation()
        guard enabled else { throw NativeXrayError.notReady }
        guard ready, process?.isRunning == true else {
            if !hasBinary { throw NativeXrayError.missingBinary }
            if !hasSubscription { throw NativeXrayError.missingLink }
            throw startupError ?? NativeXrayError.notReady
        }
    }

    func stop() {
        generation = UUID()
        startup?.cancel()
        startup = nil
        stopProcess()
        ready = false
        status = "Xray остановлен"
    }
    private func stopProcess() {
        guard let child = process else { return }
        process = nil
        if child.isRunning {
            child.terminate()
            // Bound shutdown; never terminate another application's proxy.
            for _ in 0..<20 {
                if !child.isRunning { break }
                Thread.sleep(forTimeInterval: 0.01)
            }
            if child.isRunning { _ = Darwin.kill(child.processIdentifier, SIGKILL) }
            child.waitUntilExit()
        }
    }
    private func download(_ url: URL) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: SubscriptionRedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json, text/plain, */*;q=0.1", forHTTPHeaderField: "Accept")
        request.setValue("Smotri/1.0", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else { throw NativeXrayError.http(http.statusCode) }
        guard response.expectedContentLength <= Int64(NativeXrayConfig.maxBytes) else { throw NativeXrayError.tooLarge }
        var result = Data()
        for try await byte in bytes {
            guard result.count < NativeXrayConfig.maxBytes else { throw NativeXrayError.tooLarge }
            result.append(byte)
        }
        return result
    }
    private func launch(_ config: Data) throws {
        guard Self.portProbe(bind: true) else { throw NativeXrayError.portBusy }
        let temp = directory.appendingPathComponent("config-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temp.path, contents: config, attributes: [.posixPermissions: 0o600]) else { throw NativeXrayError.launchFailed }
        defer { try? FileManager.default.removeItem(at: temp) }
        let input = try FileHandle(forReadingFrom: temp)
        defer { try? input.close() }
        // Unlink the secret configuration before spawning. Only the inherited
        // read-only descriptor remains; the configuration never appears in argv.
        try FileManager.default.removeItem(at: temp)
        let child = Process()
        child.executableURL = binary
        child.arguments = ["run", "-config", "stdin:"]
        child.currentDirectoryURL = directory
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        let token = generation
        child.terminationHandler = { _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.process = nil
                self.ready = false
                self.status = "Ядро Xray завершилось."
            }
        }
        do { try child.run(); process = child }
        catch { throw NativeXrayError.launchFailed }
    }
    private static func portProbe(bind: Bool) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = NativeXrayConfig.port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                let size = socklen_t(MemoryLayout<sockaddr_in>.size)
                return (bind ? Darwin.bind(fd, $0, size) : Darwin.connect(fd, $0, size)) == 0
            }
        }
    }
    private func safeMessage(_ error: Error) -> String {
        if let known = error as? NativeXrayError { return known.localizedDescription }
        let code = error as NSError
        return "Ошибка Xray (\(code.domain), \(code.code)). Подробности скрыты."
    }
}
