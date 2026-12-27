import SwiftUI
import Observation

@MainActor
@Observable
final class CatalogBrowserState {
    var filter = CatalogFilter()
    var showFilters = false
    var showAnnouncements = false
    var items: [Release] = []
    var genres: [Release.Genre] = []
    var currentPage = 0
    var totalPages = 1
    var loading = false
    var error: String?
    var filterError: String?
    var generation = UUID()
    var loadedKey: CatalogTaskKey?

    func clearCache() {
        generation = UUID()
        loadedKey = nil
        items = []
        genres = []
        currentPage = 0
        totalPages = 1
        loading = false
        error = nil
        filterError = nil
    }
}

struct LibrixCatalogPage: View {
    let viewport: CGSize
    let reload: Int
    @Bindable var state: CatalogBrowserState
    @Binding var selectedID: Int?
    let openUpcoming: (SearchSuggestion) -> Void
    let open: (Release) -> Void
    private var years: [Int] { Array((1960...Calendar.current.component(.year, from: Date()) + 1).reversed()) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Каталог релизов").font(.system(size: 20, weight: .medium))
                        Spacer()
                        Picker("Раздел каталога", selection: $state.showAnnouncements) {
                            Text("Релизы").tag(false)
                            Text("Анонсы").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    }.padding(.top, 16)
                    if state.showAnnouncements {
                        AnnouncementList(reload: reload, open: openUpcoming)
                    } else {
                    Text("Вы можете выбрать жанры и года для более тонкой настройки списка релизов")
                        .font(.system(size: 14)).foregroundStyle(SmotriTheme.muted).padding(.bottom, 16)
                    if state.showFilters { filters }
                    HStack(spacing: 8) {
                        Button { Task { await load(reset: true) } } label: {
                            Label("ОБНОВИТЬ", systemImage: "arrow.clockwise")
                                .font(.system(size: 14, weight: .medium)).tracking(0.8)
                                .padding(.horizontal, 16).frame(height: 48)
                                .background(SmotriTheme.button, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain).disabled(state.loading)
                        Button { withAnimation(.easeInOut(duration: 0.18)) { state.showFilters.toggle() } } label: {
                            Label("ФИЛЬТРЫ", systemImage: "line.3.horizontal.decrease")
                                .font(.system(size: 14, weight: .medium)).tracking(0.8)
                                .padding(.horizontal, 16).frame(height: 48)
                                .background(SmotriTheme.button, in: RoundedRectangle(cornerRadius: 4))
                                .overlay(alignment: .topTrailing) {
                                    if state.filter.active { Circle().fill(SmotriTheme.accent).frame(width: 8, height: 8).padding(5) }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                    if let error = state.error {
                        Text(error).font(.system(size: 13)).foregroundStyle(.orange)
                    }
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(state.items.filter { !AnnouncementIndex.shared.contains(.liberty($0)) }) { release in
                            CatalogTitleRow(title: release.name.main, subtitle: release.name.english, year: release.year,
                                            poster: PosterReference(CatalogTitleMetadata(release)), description: release.description, sources: "AniLiberty",
                                            genres: release.genreNames, type: release.type?.description ?? release.type?.value,
                                            bookmark: BookmarkTitle(id: release.shikimori?.id.map { "shiki:\($0)" } ?? "liberty:\(release.id)",
                                                                    source: "AniLiberty", sourceID: String(release.id), title: release.name.main,
                                                                    poster: release.posterURL?.absoluteString, category: .planned))
                                .onTapGesture { selectedID = release.id; open(release) }
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction { selectedID = release.id; open(release) }
                                .id(release.id)
                        }
                    }
                    if state.loading { ProgressView().frame(maxWidth: .infinity).padding(20) }
                    if state.items.isEmpty && !state.loading && state.error == nil {
                        ContentUnavailableView("Релизы не найдены", systemImage: "magnifyingglass")
                    }
                    if !state.items.isEmpty && state.currentPage < state.totalPages {
                        Button {
                            Task { await load(reset: false) }
                        } label: {
                            Text("ПОКАЗАТЬ ЕЩЕ").font(.system(size: 14, weight: .medium)).tracking(0.8)
                                .frame(maxWidth: .infinity).frame(height: 36)
                                .background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))
                        }.buttonStyle(.plain).disabled(state.loading)
                    }
                    }
                }
                .padding(.horizontal, SmotriTheme.sideInset(viewport.width))
                .padding(.bottom, 30)
            }
            .task(id: CatalogTaskKey(filter: state.filter, reload: reload)) {
                let key = CatalogTaskKey(filter: state.filter, reload: reload)
                let restore = selectedID
                if state.loadedKey != key { await load(reset: true) }
                if let restore, state.items.contains(where: { $0.id == restore }) {
                    await Task.yield()
                    proxy.scrollTo(restore, anchor: .center)
                }
            }
            .task(id: reload) {
                guard state.genres.isEmpty else { return }
                do {
                    let genres: [Release.Genre] = try await AniAPI.fetch("/anime/genres")
                    try Task.checkCancellation()
                    state.genres = genres
                }
                catch { if !Task.isCancelled { state.filterError = "Не удалось получить справочник жанров." } }
            }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Жанры").font(.system(size: 16, weight: .medium))
                Text("Вы можете отфильтровать список релизов по указанным жанрам").font(.system(size: 14)).foregroundStyle(SmotriTheme.muted)
                if let filterError = state.filterError { Text(filterError).font(.caption).foregroundStyle(.orange) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(state.genres, id: \.name) { genre in
                        if let id = genre.id {
                            Toggle(genre.name, isOn: Binding(get: { state.filter.genres.contains(id) }, set: { enabled in
                                if enabled { state.filter.genres.insert(id) } else { state.filter.genres.remove(id) }
                            })).toggleStyle(.checkbox)
                        }
                    }
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 10) {
                Text("Период").font(.system(size: 16, weight: .medium))
                Text("Вы можете отфильтровать список релизов по годам выпуска").font(.system(size: 14)).foregroundStyle(SmotriTheme.muted)
                HStack {
                    Picker("С", selection: $state.filter.fromYear) {
                        Text("Любой год").tag(Int?.none)
                        ForEach(years, id: \.self) { Text(String($0)).tag(Optional($0)) }
                    }
                    Picker("По", selection: $state.filter.toYear) {
                        Text("Любой год").tag(Int?.none)
                        ForEach(years, id: \.self) { Text(String($0)).tag(Optional($0)) }
                    }
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 10) {
                Text("Сортировка").font(.system(size: 16, weight: .medium))
                Text("Вы можете отсортировать список релизов по популярности или новизне").font(.system(size: 14)).foregroundStyle(SmotriTheme.muted)
                Picker("Сортировка", selection: $state.filter.popular) {
                    Text("По новизне").tag(false)
                    Text("По популярности").tag(true)
                }.labelsHidden().frame(maxWidth: 320)
                if state.filter.active { Button("Сбросить фильтры") { state.filter = CatalogFilter() }.buttonStyle(LibrixButtonStyle()) }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))
        }
    }

    private func load(reset: Bool) async {
        if !reset && state.loading { return }
        if let from = state.filter.fromYear, let to = state.filter.toYear, from > to {
            state.error = "Начальный год должен быть не позже конечного."
            return
        }
        let request = UUID()
        state.generation = request
        let page = reset ? 1 : state.currentPage + 1
        let snapshot = state.filter
        state.loading = true; state.error = nil
        defer { if state.generation == request { state.loading = false } }
        do {
            let response: FavoritesPage = try await AniAPI.fetch("/anime/catalog/releases", query: snapshot.query(page: page))
            guard !Task.isCancelled, state.generation == request, snapshot == state.filter else { return }
            for release in response.data {
                if release.isAnnouncement { AnnouncementIndex.shared.record(.liberty(release)) }
                else if release.freshAt != nil { AnnouncementIndex.shared.released(.liberty(release)) }
            }
            if reset { state.items = response.data }
            else {
                var known = Set(state.items.map(\.id))
                state.items.append(contentsOf: response.data.filter { known.insert($0.id).inserted })
            }
            state.currentPage = response.meta.pagination.currentPage
            state.totalPages = response.meta.pagination.totalPages
            state.loadedKey = CatalogTaskKey(filter: snapshot, reload: reload)
        } catch {
            guard !Task.isCancelled, state.generation == request else { return }
            state.error = "Не удалось загрузить каталог. " + error.localizedDescription
        }
    }
}

struct CatalogTaskKey: Hashable {
    let filter: CatalogFilter
    let reload: Int
}

private struct AnnouncementList: View {
    let reload: Int
    let open: (SearchSuggestion) -> Void
    @State private var page = 1
    @State private var loading = false
    @State private var failed = false
    @State private var more = true
    @State private var retry = 0

    var body: some View {
        let rows = FeedTitle.interleaved([AnnouncementIndex.shared.entries.map { FeedTitle($0) }])
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(rows) { row in
                if let source = row.source {
                    let info = source.metadata
                    CatalogTitleRow(title: row.title, subtitle: info.originalTitle, year: info.year,
                                    poster: row.poster, description: AnnouncementIndex.shared.date(for: source).map { "Премьера · " + $0 },
                                    sources: info.provider.rawValue, genres: source.genres, type: "Анонс", bookmark: source.bookmark)
                        .contentShape(Rectangle()).onTapGesture { open(source) }
                        .accessibilityAddTraits(.isButton).accessibilityAction { open(source) }
                }
            }
            if loading { ProgressView().frame(maxWidth: .infinity) }
            if failed {
                Button("Обновить анонсы") { retry += 1 }.buttonStyle(LibrixButtonStyle())
            } else if more && !loading {
                Color.clear.frame(height: 1).onAppear { if !rows.isEmpty { page += 1 } }
            } else if rows.isEmpty && !loading {
                Text("Анонсов пока нет").foregroundStyle(SmotriTheme.muted)
            }
        }
        .task(id: [page, reload, retry, YummyAnime.shared.revision]) {
            loading = true
            defer { loading = false }
            let index = page
            async let anime = try? AnimeGoSearch.catalog(page: index, announcements: true)
            async let yummy = try? YummyAnime.shared.catalog(page: index, announcements: true)
            let (go, ya) = await (anime, yummy)
            guard !Task.isCancelled else { return }
            failed = go == nil && ya == nil
            let groups = [(go ?? []).map { FeedTitle(.animeGo($0)) }, (ya ?? []).map { FeedTitle(.yummy($0)) }]
            let before = AnnouncementIndex.shared.entries.count
            for row in FeedTitle.interleaved(groups) {
                if let source = row.source { AnnouncementIndex.shared.record(source) }
            }
            more = AnnouncementIndex.shared.entries.count > before || (index == 1 && !failed)
        }
    }
}
