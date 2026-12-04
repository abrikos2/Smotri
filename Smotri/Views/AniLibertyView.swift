import SwiftUI
import AVKit



enum LibraryPage: String, CaseIterable {
    case releases = "Релизы"
    case catalog = "Каталог"
    case favorites = "Избранное"
    case history = "История просмотров"

    var icon: String {
        switch self {
        case .releases: "rectangle.split.3x1"
        case .catalog: "folder"
        case .favorites: "star.fill"
        case .history: "clock.arrow.circlepath"
        }
    }
}

private indirect enum DetailRoute {
    case release(Release)
    case animeGo(AnimeGoTitle)
    case yummy(YummyTitle, returnTo: DetailRoute?)
}

struct AniLibertyView: View {
    @State private var page: LibraryPage = .releases
    @State private var releases: [Release] = []
    @State private var animeGo: [AnimeGoTitle] = []
    @State private var yummy = YummyAnime.shared
    @State private var yummyItems: [YummyTitle] = []
    @State private var yummyError: String?
    @State private var showYummySettings = false
    @State private var account = AniLibertyAccount.shared
    @State private var showAccount = false
    @State private var animeGoError = false
    @State private var history = WatchHistory.shared
    @State private var historyError: String?
    @Environment(\.openURL) private var openURL
    @State private var search = ""
    @State private var route: DetailRoute?
    @State private var autoStart = false
    @State private var loading = false
    @State private var error: String?
    @State private var olderPage = 0
    @State private var loadingOlder = false
    @State private var hasOlder = true
    @State private var olderError: String?

    var body: some View {
        if case let .yummy(title, parent) = route {
            UnifiedSourceDetailView(source: .yummy(title), autoStart: autoStart, onRelatedYummy: { next in
                autoStart = false
                route = .yummy(next, returnTo: .yummy(title, returnTo: parent))
            }) { autoStart = false; route = parent }
            .id("yummy:\(title.id)")
        } else if case let .animeGo(title) = route {
            UnifiedSourceDetailView(source: .animeGo(title), autoStart: autoStart) { autoStart = false; route = nil }
                .id(title.id)
        } else if case let .release(selected) = route {
            ReleaseDetailView(release: selected, animeGo: animeGo.first { matches(selected, $0) },
                              yummyTitle: yummyItems.first { matchesYummy(selected, $0) },
                              autoStart: autoStart,
                              onYummy: { route = .yummy($0, returnTo: .release(selected)) }) {
                autoStart = false
                route = nil
            }
        } else {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        LibraryNavigationBar(page: $page) { item in
                            if item == .releases {
                                search = ""
                                olderPage = 0
                                hasOlder = true
                                olderError = nil
                                Task { await load() }
                            }
                        }
                        HStack(spacing: 6) {
                            TextField("Поиск релиза ...", text: $search)
                                .textFieldStyle(.plain)
                                .font(.system(size: 16))
                                .onChange(of: search) { _, value in if !value.isEmpty { page = .catalog } }
                            if !search.isEmpty {
                                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(Color(white: 0.38), in: RoundedRectangle(cornerRadius: 4))
                        HStack(spacing: 0) {
                            Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }.help("Обновить")
                            Button { page = .history } label: { Image(systemName: "clock.arrow.circlepath") }.help("История просмотров")
                            Button { showYummySettings = true } label: { Image(systemName: "gearshape.fill") }.help("Настройки YummyAnime")
                            Menu {
                                Button("Аккаунт AniLiberty") { showAccount = true }
                                Button("Вход AnimeGo") { if let url = URL(string: "https://animego.org/login") { openURL(url) } }
                            } label: { Image(systemName: "person.crop.circle.fill").font(.system(size: 22)) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                        .font(.system(size: 20))
                        .buttonStyle(LibrixIconButtonStyle(size: 38))
                    }
                    .frame(height: SmotriTheme.toolbarHeight)
                    .padding(.horizontal, SmotriTheme.sideInset(geometry.size.width))
                    switch page {
                    case .releases:
                        releaseWheel(viewport: geometry.size)
                    case .catalog:
                        catalog
                    case .favorites:
                        BookmarksPage(account: account, viewport: geometry.size, openError: historyError) { item in
                            Task { await openBookmark(item) }
                        }
                    case .history:
                        HistoryPage(history: history, openError: historyError) { item in
                            Task { await openHistory(item) }
                        }
                    }
                }
            }
            .background(SmotriTheme.background)
            .sheet(isPresented: $showYummySettings) { YummySettingsView(service: yummy) }
            .sheet(isPresented: $showAccount) { AccountView(account: account) }
            .task(id: account.token) {
                await history.syncFromAniLiberty()
            }
        }
    }

    private func releaseWheel(viewport: CGSize) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if loading && releases.isEmpty {
                    ProgressView("Загрузка релизов…")
                } else if let error, releases.isEmpty {
                    ContentUnavailableView("Не удалось загрузить релизы", systemImage: "wifi.exclamationmark",
                                           description: Text(error))
                    Button("Повторить") { Task { await load() } }
                } else if let featured = releases.first {
                    FeaturedReleaseView(releases: releases, featured: featured, viewport: viewport, openDetail: {
                        autoStart = false; route = .release($0)
                    }) {
                        autoStart = true
                        route = .release($0)
                    }
                    Button(loadingOlder ? "Загрузка…" : "Загрузить более старые релизы") {
                        Task { await loadOlderReleases() }
                    }
                    .disabled(loadingOlder || !hasOlder)
                    if let olderError { Text(olderError).foregroundStyle(.secondary) }
                }
            }
            .padding(.horizontal, SmotriTheme.sideInset(viewport.width))
            .padding(.vertical, 15)
            .frame(maxWidth: .infinity, minHeight: max(0, viewport.height - SmotriTheme.toolbarHeight), alignment: .leading)
        }
        .background(SmotriTheme.background)
        .task(id: yummy.revision) { await load() }
    }

    private func loadOlderReleases() async {
        guard !loadingOlder, hasOlder else { return }
        loadingOlder = true
        olderError = nil
        defer { loadingOlder = false }
        do {
            let result: FavoritesPage = try await AniAPI.fetch("/anime/catalog/releases", query: [
                .init(name: "page", value: String(olderPage + 1)),
                .init(name: "limit", value: "50"),
                .init(name: "f[sorting]", value: "YEAR_DESC")
            ])
            guard page == .releases else { return }
            let known = Set(releases.map(\.id))
            releases.append(contentsOf: result.data.filter { !known.contains($0.id) })
            olderPage = result.meta.pagination.currentPage
            hasOlder = olderPage < result.meta.pagination.totalPages && !result.data.isEmpty
        } catch {
            olderError = "Не удалось загрузить дополнительные релизы."
        }
    }

    private var catalog: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(search.isEmpty ? "Каталог релизов" : "Результаты поиска").font(.system(size: 20, weight: .medium))
                Text("Выберите релиз для просмотра").font(.system(size: 14)).foregroundStyle(.secondary)
            }

            if let historyError = historyError ?? history.syncError {
                Text(historyError).font(.caption).foregroundStyle(.secondary)
            }
            if search.isEmpty && !history.entries.isEmpty {
                Text("Продолжить просмотр").font(.headline)
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(history.entries) { item in
                            Button {
                                Task { await openHistory(item) }
                            } label: {
                                HStack(spacing: 10) {
                                    AsyncImage(url: item.poster.flatMap {
                                        URL(string: $0, relativeTo: URL(string: "https://api.anilibria.app"))?.absoluteURL
                                    }) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: {
                                        Rectangle().fill(.white.opacity(0.08))
                                            .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
                                    }
                                    .frame(width: 55, height: 75)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title).font(.headline).lineLimit(2)
                                        Text(episodeDisplayTitle(item.episodeNumber))
                                            .font(.caption).foregroundStyle(.secondary)
                                        Text("Просмотрено: \(item.completedEpisodeIDs.count)")
                                            .font(.caption2).foregroundStyle(.secondary)
                                        if item.duration > 0 {
                                            ProgressView(value: min(item.position / item.duration, 1))
                                                .controlSize(.small)
                                        }
                                    }
                                }
                                .padding(10)
                                .frame(width: 260, alignment: .leading)
                                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if !yummy.hasKey {
                Text("Добавьте ключ YummyAnime в настройках, чтобы включить его каталог.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let yummyError {
                Text(yummyError).font(.caption).foregroundStyle(.secondary)
            }
            if let error, !animeGo.isEmpty {
                Text("AniLiberty временно недоступен: \(error)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if animeGoError {
                Text("AnimeGo временно недоступен. Показаны результаты AniLiberty.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if loading && releases.isEmpty && animeGo.isEmpty && yummyItems.isEmpty {
                Spacer()
                ProgressView("Загрузка каталога…").frame(maxWidth: .infinity)
                Spacer()
            } else if let error, releases.isEmpty && animeGo.isEmpty && yummyItems.isEmpty {
                ContentUnavailableView {
                    Label("Не удалось загрузить каталог", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Повторить") { Task { await load() } }
                }
            } else if releases.isEmpty && animeGo.isEmpty && yummyItems.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(releases) { release in
                            CatalogTitleRow(title: release.name.main, subtitle: release.name.english,
                                                year: release.year, posterURL: release.posterURL,
                                                description: release.description,
                                                sources: ["AniLiberty",
                                                    animeGo.contains { matches(release, $0) } ? "AnimeGo" : nil,
                                                    yummyItems.contains { matchesYummy(release, $0) } ? "YummyAnime" : nil]
                                                    .compactMap { $0 }.joined(separator: " · "))
                            .contentShape(Rectangle())
                            .gesture(TapGesture(count: 2).onEnded {
                                autoStart = true; route = .release(release)
                            }.exclusively(before: TapGesture().onEnded {
                                autoStart = false; route = .release(release)
                            }))
                        }
                        ForEach(yummyItems.filter { candidate in
                            !releases.contains { matchesYummy($0, candidate) }
                        }) { item in
                            CatalogTitleRow(title: item.title, subtitle: nil, year: item.year,
                                                posterURL: item.posterURL, description: item.description,
                                                sources: "YummyAnime")
                            .contentShape(Rectangle())
                            .gesture(TapGesture(count: 2).onEnded {
                                autoStart = true; route = .yummy(item, returnTo: nil)
                            }.exclusively(before: TapGesture().onEnded {
                                autoStart = false; route = .yummy(item, returnTo: nil)
                            }))
                        }
                        ForEach(animeGo.filter { candidate in
                            !releases.contains { matches($0, candidate) }
                        }) { title in
                            CatalogTitleRow(title: title.title, subtitle: title.english, year: title.year,
                                                posterURL: title.posterURL, description: nil, sources: "AnimeGo")
                            .contentShape(Rectangle())
                            .gesture(TapGesture(count: 2).onEnded {
                                autoStart = true; route = .animeGo(title)
                            }.exclusively(before: TapGesture().onEnded {
                                autoStart = false; route = .animeGo(title)
                            }))
                        }
                    }
                    .padding(.bottom, 20)
                }
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SmotriTheme.background)
        .task(id: "\(search):\(yummy.revision)") {
            if !search.isEmpty {
                try? await Task.sleep(for: .milliseconds(350))
            }
            guard !Task.isCancelled else { return }
            await load()
        }
    }

    private func openBookmark(_ item: BookmarkTitle) async {
        autoStart = false
        do {
            switch item.source {
            case "AniLiberty":
                let release: Release = try await AniAPI.fetch("/anime/releases/\(item.sourceID)")
                route = .release(release)
            case "AnimeGo":
                let results = try await AnimeGoSearch.search(item.title)
                guard let match = results.first(where: { $0.path == item.sourceID }) else { throw URLError(.resourceUnavailable) }
                route = .animeGo(match)
            case "YummyAnime":
                let results = try await yummy.search(item.title)
                guard let match = results.first(where: { String($0.id) == item.sourceID }) else { throw URLError(.resourceUnavailable) }
                route = .yummy(match, returnTo: nil)
            default:
                throw URLError(.resourceUnavailable)
            }
            historyError = nil
        } catch {
            historyError = "Не удалось открыть тайтл: \(error.localizedDescription)"
        }
    }

    private func openHistory(_ item: WatchProgress) async {
        do {
            if item.source == "YummyAnime", let sourceID = item.sourceID {
                let titles = try await yummy.search(item.title)
                guard let match = titles.first(where: { String($0.id) == sourceID }) else {
                    throw URLError(.resourceUnavailable)
                }
                historyError = nil
                autoStart = true
                route = .yummy(match, returnTo: nil)
                return
            }
            if item.releaseID < 0 {
                let titles = try await AnimeGoSearch.search(item.title)
                guard let match = titles.first(where: { $0.path.split(separator: "-").last.flatMap { Int($0) } == -item.releaseID }) else {
                    throw URLError(.resourceUnavailable)
                }
                historyError = nil
                autoStart = true
                route = .animeGo(match)
                return
            }
            let release: Release = try await AniAPI.fetch("/anime/releases/\(item.releaseID)")
            historyError = nil
            autoStart = true
            route = .release(release)
        } catch {
            historyError = "Не удалось открыть сохранённый релиз: \(error.localizedDescription)"
        }
    }

    private func load() async {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        loading = true
        error = nil
        animeGoError = false
        async let libertyResult = loadLiberty(query)
        async let goResult = loadAnimeGo(query)
        async let yummyResult = loadYummy(query)
        let (liberty, go, yummyResponse) = await (libertyResult, goResult, yummyResult)
        guard !Task.isCancelled, query == search.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        switch liberty {
        case .success(let values): releases = values
        case .failure(let failure):
            releases = []
            error = failure.localizedDescription
        }
        switch go {
        case .success(let values): animeGo = values
        case .failure:
            animeGo = []
            animeGoError = true
        }
        switch yummyResponse {
        case .success(let values): yummyItems = values; yummyError = nil
        case .failure(let failure): yummyItems = []; yummyError = failure.localizedDescription
        }
        loading = false
    }

    private func loadYummy(_ query: String) async -> Result<[YummyTitle], Error> {
        guard yummy.hasKey else { return .success([]) }
        do { return .success(try await yummy.search(query)) }
        catch { return .failure(error) }
    }

    private func loadLiberty(_ query: String) async -> Result<[Release], Error> {
        do {
            let values: [Release]
            if query.isEmpty {
                values = try await AniAPI.fetch("/anime/releases/latest", query: [.init(name: "limit", value: "30")])
            } else {
                values = try await AniAPI.fetch("/app/search/releases", query: [.init(name: "query", value: query)])
            }
            return .success(values)
        } catch { return .failure(error) }
    }

    private func loadAnimeGo(_ query: String) async -> Result<[AnimeGoTitle], Error> {
        guard !query.isEmpty else { return .success([]) }
        do { return .success(try await AnimeGoSearch.search(query)) }
        catch { return .failure(error) }
    }
}

