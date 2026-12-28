import CryptoKit
import Foundation
import ImageIO

struct PosterReference: Hashable, Sendable {
    let url: URL?
    let aniLibertyURL: URL?
    let shikimoriID: Int?
    let keys: [String]
    var alternatives: [URL] = []
    var animeGoPath: String?

    init(history: WatchHistoryTitle) {
        let item = history.latest
        func url(_ record: WatchProgress) -> URL? {
            guard let raw = record.poster, !raw.isEmpty else { return nil }
            return URL(string: raw, relativeTo: URL(string: "https://api.anilibria.app"))?.absoluteURL
        }
        let liberty = history.records.first { $0.releaseID > 0 && $0.poster != nil }
        self.init(url: url(item), aniLibertyURL: liberty.flatMap(url), title: item.title,
                  year: item.titleYear ?? liberty?.titleYear, shikimoriID: item.shikimoriID ?? liberty?.shikimoriID)
        alternatives = history.records.dropFirst().compactMap(url)
        animeGoPath = history.records.compactMap(\.remotePath).first { $0.hasPrefix("/anime/") }
    }

    init(url: URL?, aniLibertyURL: URL? = nil, title: String = "", year: Int? = nil, shikimoriID: Int? = nil) {
        self.url = url
        self.aniLibertyURL = aniLibertyURL
        self.shikimoriID = shikimoriID
        let name = matchKey(title)
        keys = [shikimoriID.map { "shiki:\($0)" }, year.flatMap { name.count >= 5 ? "title:\($0):\(name)" : nil }]
            .compactMap { $0 }
    }

    init(_ metadata: CatalogTitleMetadata, preferredAniLibertyURL: URL? = nil) {
        self.init(url: metadata.posterURL,
                  aniLibertyURL: preferredAniLibertyURL ?? (metadata.provider == .aniLiberty ? metadata.posterURL : nil),
                  title: metadata.title, year: metadata.year, shikimoriID: metadata.shikimoriID)
    }
}

actor PosterCache {
    static let shared = PosterCache(directory: URL.cachesDirectory.appending(path: "SmotriPosters", directoryHint: .isDirectory))

    private struct Preferred: Codable {
        let file: String
        let shikimoriID: Int?
    }

    private let directory: URL
    private let fetch: @Sendable (URL) async throws -> (Data, URLResponse)
    private var preferred: [String: Preferred]?
    private var inFlight: [URL: Task<Data?, Never>] = [:]
    private var generation = 0
    private let maxImageBytes = 8 * 1024 * 1024
    private let maxIdleAge: TimeInterval = 30 * 24 * 60 * 60
    private var indexURL: URL { directory.appending(path: "index.json") }

    init(directory: URL, fetch: @escaping @Sendable (URL) async throws -> (Data, URLResponse) = { url in
        try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 12))
    }) {
        self.directory = directory
        self.fetch = fetch
    }

    func data(for poster: PosterReference) async -> Data? {
        let revision = generation
        // A known AniLiberty URL can refresh its image and register the current title.
        if let url = poster.aniLibertyURL, let data = await image(at: url), generation == revision {
            remember(fileName(for: url), for: poster)
            return data
        }
        guard generation == revision, !Task.isCancelled else { return nil }
        loadIndex()
        for key in poster.keys {
            guard let entry = preferred?[key], isCacheFile(entry.file),
                  poster.shikimoriID == nil || entry.shikimoriID == nil || poster.shikimoriID == entry.shikimoriID else { continue }
            if let data = cachedFile(entry.file) { return data }
        }
        var tried = Set([poster.aniLibertyURL].compactMap { $0 })
        for url in [poster.url].compactMap({ $0 }) + poster.alternatives where tried.insert(url).inserted {
            guard generation == revision, !Task.isCancelled else { return nil }
            if let data = await image(at: url) { return data }
        }
        guard let path = poster.animeGoPath, generation == revision, !Task.isCancelled else { return nil }
        let title = AnimeGoTitle(path: path, title: "", english: nil, year: nil, posterURL: nil)
        guard let url = try? await AnimeGoSearch.page(for: title).posterURL,
              !tried.contains(url), generation == revision, !Task.isCancelled else { return nil }
        return await image(at: url)
    }

    /// The entire flat directory is removed, including the poster lookup index.
    func diskBytes() throws -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        } catch CocoaError.fileReadNoSuchFile { return 0 }

        return try files.reduce(into: Int64(0)) { bytes, url in
            let values = try url.resourceValues(forKeys: keys)
            if values.isRegularFile == true { bytes += Int64(values.fileSize ?? 0) }
        }
    }

    func clear() throws {
        generation += 1
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        preferred = [:]
    }

    private func image(at url: URL) async -> Data? {
        guard url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil else { return nil }
        let file = fileName(for: url)
        if let cached = cachedFile(file) { return cached }
        if let task = inFlight[url] { return await task.value }
        let revision = generation
        let task = Task { await download(url, to: file, revision: revision) }
        inFlight[url] = task
        let data = await task.value
        guard generation == revision else { return nil }
        inFlight[url] = nil
        return data
    }

    private func download(_ url: URL, to file: String, revision: Int) async -> Data? {
        guard let (data, response) = try? await fetch(url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              generation == revision, !Task.isCancelled, data.count <= maxImageBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height) else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: file), options: .atomic)
            trimUnused()
        } catch {
            // A cache write failure must not prevent the image from being displayed.
        }
        return data
    }

    private func fileName(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined() + ".img"
    }

    private func isCacheFile(_ name: String) -> Bool {
        name.count == 68 && name.hasSuffix(".img") && name.dropLast(4).allSatisfy(\.isHexDigit)
    }

    private func cachedFile(_ name: String) -> Data? {
        let url = directory.appending(path: name)
        let now = Date()
        guard let lastUse = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              lastUse > now.addingTimeInterval(-maxIdleAge),
              let data = try? Data(contentsOf: url) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        return data
    }

    private func loadIndex() {
        guard preferred == nil else { return }
        preferred = (try? JSONDecoder().decode([String: Preferred].self, from: Data(contentsOf: indexURL))) ?? [:]
    }

    private func remember(_ file: String, for poster: PosterReference) {
        guard !poster.keys.isEmpty, FileManager.default.fileExists(atPath: directory.appending(path: file).path) else { return }
        loadIndex()
        let entry = Preferred(file: file, shikimoriID: poster.shikimoriID)
        var changed = false
        for key in poster.keys where preferred?[key]?.file != file || preferred?[key]?.shikimoriID != entry.shikimoriID {
            preferred?[key] = entry
            changed = true
        }
        if changed { saveIndex() }
    }

    private func saveIndex() {
        guard let preferred, let data = try? JSONEncoder().encode(preferred) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    func trimUnused(now: Date = Date()) {
        let fields: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: Array(fields), options: [.skipsHiddenFiles]) else { return }
        let files = urls.filter { isCacheFile($0.lastPathComponent) }.compactMap { url in
            (try? url.resourceValues(forKeys: fields)).map { (url, $0.fileSize ?? 0, $0.contentModificationDate ?? .distantPast) }
        }.sorted { $0.2 > $1.2 }
        var bytes = 0
        var removed = Set<String>()
        let cutoff = now.addingTimeInterval(-maxIdleAge)
        for (index, file) in files.enumerated() {
            bytes += file.1
            if file.2 <= cutoff || index >= 400 || bytes > 96 * 1024 * 1024 {
                if (try? FileManager.default.removeItem(at: file.0)) != nil {
                    removed.insert(file.0.lastPathComponent)
                }
            }
        }
        if !removed.isEmpty {
            loadIndex()
            preferred = preferred?.filter { !removed.contains($0.value.file) }
            saveIndex()
        }
    }
}
