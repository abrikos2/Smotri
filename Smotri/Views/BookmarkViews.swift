import Foundation
import AppKit
import ImageIO
import SwiftUI
import Observation



/// Shared decoded-poster cache. Loading finishes only after pixels are decoded.
@MainActor
final class PosterImageCache {
    static let shared = PosterImageCache()
    private let images = NSCache<NSURL, NSImage>()
    private var pending: [URL: Task<Void, Never>] = [:]
    private var failedUntil: [URL: Date] = [:]
    private let session: URLSession
    private let fetch: (@MainActor (URL) async throws -> (Data, URLResponse))?

    init(fetch: (@MainActor (URL) async throws -> (Data, URLResponse))? = nil) {
        self.fetch = fetch
        images.countLimit = 256
        images.totalCostLimit = 128 * 1024 * 1024
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: config)
    }

    func image(for url: URL) -> NSImage? { images.object(forKey: url as NSURL) }
    func settled(_ url: URL) -> Bool {
        image(for: url) != nil || (failedUntil[url] ?? .distantPast) > Date()
    }

    func load(_ url: URL) async -> NSImage? {
        if let image = image(for: url) { return image }
        guard !settled(url) else { return nil }
        if let task = pending[url] {
            await task.value
            return image(for: url)
        }
        let task = Task { @MainActor [self] in
            defer { pending[url] = nil }
            do {
                guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                      url.user == nil, url.password == nil else { throw URLError(.badURL) }
                let (data, response): (Data, URLResponse)
                if let fetch { (data, response) = try await fetch(url) }
                else { (data, response) = try await session.data(from: url) }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1024,
                        kCGImageSourceShouldCacheImmediately: true
                      ] as CFDictionary) else { throw URLError(.cannotDecodeContentData) }
                let image = NSImage(cgImage: bitmap, size: NSSize(width: CGFloat(bitmap.width), height: CGFloat(bitmap.height)))
                images.setObject(image, forKey: url as NSURL, cost: bitmap.bytesPerRow * bitmap.height)
            } catch {
                failedUntil = failedUntil.filter { $0.value > Date() }
                failedUntil[url] = Date().addingTimeInterval(30)
            }
        }
        pending[url] = task
        await task.value
        return image(for: url)
    }
}

/// Keep each currently displayed batch of posters alive until its view leaves.
private struct PreparedPostersKey: EnvironmentKey {
    static let defaultValue: [URL: NSImage] = [:]
}
private extension EnvironmentValues {
    var preparedPosters: [URL: NSImage] {
        get { self[PreparedPostersKey.self] }
        set { self[PreparedPostersKey.self] = newValue }
    }
}

struct PosterGate<Content: View>: View {
    let urls: [URL?]
    @ViewBuilder let content: () -> Content
    @State private var completed: [URL]? = nil
    @State private var prepared: [URL: NSImage] = [:]
    private var keys: [URL] {
        Array(Set(urls.compactMap { $0 })).sorted { $0.absoluteString < $1.absoluteString }
    }

    var body: some View {
        Group {
            if keys.isEmpty || completed == keys || keys.allSatisfy({ PosterImageCache.shared.settled($0) }) {
                content().environment(\.preparedPosters, prepared)
            } else {
                ProgressView("Загрузка изображений…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
            }
        }
        .task(id: keys) {
            let current = keys
            var result: [URL: NSImage] = [:]
            // Bound concurrent requests so a long list does not overwhelm the host.
            for start in stride(from: 0, to: current.count, by: 8) {
                guard !Task.isCancelled else { return }
                let batch = Array(current[start..<min(start + 8, current.count)])
                await withTaskGroup(of: Void.self) { group in
                    for url in batch {
                        group.addTask { @MainActor in
                            _ = await PosterImageCache.shared.load(url)
                        }
                    }
                }
                for url in batch { result[url] = PosterImageCache.shared.image(for: url) }
            }
            guard !Task.isCancelled else { return }
            prepared = result
            completed = current
        }
    }
}

struct CachedPoster<Content: View, Placeholder: View>: View {
    let url: URL?
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder
    @Environment(\.preparedPosters) private var prepared
    @State private var loaded: NSImage?
    @State private var loadedURL: URL?

    var body: some View {
        Group {
            if let url, let image = prepared[url] ?? PosterImageCache.shared.image(for: url) ?? (loadedURL == url ? loaded : nil) {
                content(Image(nsImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { return }
            if prepared[url] != nil { return }
            let image = await PosterImageCache.shared.load(url)
            guard !Task.isCancelled else { return }
            loaded = image
            loadedURL = url
        }
    }
}

struct BookmarkMenu: View {
    let title: BookmarkTitle
    @State private var store = BookmarkStore.shared

    var body: some View {
        Menu {
            ForEach(BookmarkCategory.allCases) { category in
                Button {
                    store.set(title, category: category)
                } label: {
                    if store.category(for: title.id) == category {
                        Label(category.rawValue, systemImage: "checkmark")
                    } else {
                        Text(category.rawValue)
                    }
                }
            }
            if store.category(for: title.id) != nil {
                Divider()
                Button("Убрать из списка") { store.set(title, category: nil) }
            }
        } label: {
            Image(systemName: store.category(for: title.id) == nil ? "star" : "star.fill")
                .font(.system(size: 18))
                .frame(width: 48, height: 36)
                .background(store.category(for: title.id) == nil ? SmotriTheme.button : SmotriTheme.accent,
                            in: RoundedRectangle(cornerRadius: 4))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Избранное")
        .help(store.category(for: title.id)?.rawValue ?? "Добавить в список")
    }
}

struct UniversalTitleHeader: View {
    let content: TitlePresentation
    var bookmark: BookmarkTitle? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 32) {
                CachedPoster(url: content.posterURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(SmotriTheme.surface)
                }
                .frame(width: SmotriTheme.releaseAvatar, height: SmotriTheme.releaseAvatar)
                .clipped()
                .clipShape(Circle())
                VStack(alignment: .leading, spacing: 12) {
                    Text(content.title).font(.system(size: 34, weight: .black))
                    if let subtitle = content.subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 4) {
                        if let bookmark { BookmarkMenu(title: bookmark) }
                        if let year = content.year {
                            Text(String(year)).font(.system(size: 14)).padding(.horizontal, 12).frame(height: 36)
                                .background(Color(white: 0.26), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            if let description = content.description, !description.isEmpty {
                Text(description).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}


struct CatalogTitleRow: View {
    let title: String
    let subtitle: String?
    let year: Int?
    let posterURL: URL?
    let description: String?
    let sources: String
    var genres: [String] = []
    var type: String? = nil
    var bookmark: BookmarkTitle? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            CachedPoster(url: posterURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(.white.opacity(0.08))
                    .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
            }
            .frame(width: 160, height: 240)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 20, weight: .medium)).lineLimit(2).padding(.top, 16)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                if !genres.isEmpty {
                    Text(genres.joined(separator: " | ")).font(.system(size: 14)).foregroundStyle(SmotriTheme.muted)
                }
                HStack(spacing: 4) {
                    if let bookmark { BookmarkMenu(title: bookmark) }
                    if let year {
                        Text(String(year))
                            .font(.system(size: 14)).padding(.horizontal, 12).frame(height: 36)
                            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 4))
                    }
                    if let type {
                        Text(type).font(.system(size: 14)).padding(.horizontal, 12).frame(height: 36)
                            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                if let description, !description.isEmpty {
                    Text(description).font(.system(size: 14)).foregroundStyle(SmotriTheme.muted).lineSpacing(4).lineLimit(4).frame(maxHeight: 85, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
