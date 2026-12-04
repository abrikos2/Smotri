import SwiftUI

struct LibrixCatalogPage: View {
    let viewport: CGSize
    let reload: Int
    @Binding var selectedID: Int?
    let open: (Release) -> Void
    @State private var filter = CatalogFilter()
    @State private var showFilters = false
    @State private var items: [Release] = []
    @State private var genres: [Release.Genre] = []
    @State private var currentPage = 0
    @State private var totalPages = 1
    @State private var loading = false
    @State private var error: String?
    @State private var filterError: String?
    @State private var generation = UUID()
    private var years: [Int] { Array((1960...Calendar.current.component(.year, from: Date()) + 1).reversed()) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Каталог релизов").font(.system(size: 20, weight: .medium)).padding(.top, 16)
                    Text("Вы можете выбрать жанры и года для более тонкой настройки списка релизов")
                        .font(.system(size: 14)).foregroundStyle(SmotriTheme.muted).padding(.bottom, 16)
                    if showFilters { filters }
                    HStack(spacing: 8) {
                        Button { Task { await load(reset: true) } } label: {
                            Label("ОБНОВИТЬ", systemImage: "arrow.clockwise")
                                .font(.system(size: 14, weight: .medium)).tracking(0.8)
                                .padding(.horizontal, 16).frame(height: 48)
                                .background(SmotriTheme.button, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain).disabled(loading)
                        Button { withAnimation(.easeInOut(duration: 0.18)) { showFilters.toggle() } } label: {
                            Label("ФИЛЬТРЫ", systemImage: "line.3.horizontal.decrease")
                                .font(.system(size: 14, weight: .medium)).tracking(0.8)
                                .padding(.horizontal, 16).frame(height: 48)
                                .background(SmotriTheme.button, in: RoundedRectangle(cornerRadius: 4))
                                .overlay(alignment: .topTrailing) {
                                    if filter.active { Circle().fill(SmotriTheme.accent).frame(width: 8, height: 8).padding(5) }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                    if let error {
                        Text(error).font(.system(size: 13)).foregroundStyle(.orange)
                    }
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(items) { release in
                            CatalogTitleRow(title: release.name.main, subtitle: release.name.english, year: release.year,
                                            posterURL: release.posterURL, description: release.description, sources: "AniLiberty",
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
                    if loading { ProgressView().frame(maxWidth: .infinity).padding(20) }
                    if items.isEmpty && !loading && error == nil {
                        ContentUnavailableView("Релизы не найдены", systemImage: "magnifyingglass")
                    }
                    if !items.isEmpty && currentPage < totalPages {
                        Button {
                            Task { await load(reset: false) }
                        } label: {
                            Text("ПОКАЗАТЬ ЕЩЕ").font(.system(size: 14, weight: .medium)).tracking(0.8)
                                .frame(maxWidth: .infinity).frame(height: 36)
                                .background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))
                        }.buttonStyle(.plain).disabled(loading)
                    }
                }
                .padding(.horizontal, SmotriTheme.sideInset(viewport.width))
                .padding(.bottom, 30)
            }
            .task(id: CatalogTaskKey(filter: filter, reload: reload)) {
                let restore = selectedID
                await load(reset: true)
                if let restore { proxy.scrollTo(restore, anchor: .center) }
            }
            .task {
                do { genres = try await AniAPI.fetch("/anime/genres") }
                catch { if !Task.isCancelled { filterError = "Не удалось получить справочник жанров." } }
            }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Жанры").font(.system(size: 16, weight: .medium))
                Text("Вы можете отфильтровать список релизов по указанным жанрам").font(.system(size: 14)).foregroundStyle(SmotriTheme.muted)
                if let filterError { Text(filterError).font(.caption).foregroundStyle(.orange) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(genres, id: \.name) { genre in
                        if let id = genre.id {
                            Toggle(genre.name, isOn: Binding(get: { filter.genres.contains(id) }, set: { enabled in
                                if enabled { filter.genres.insert(id) } else { filter.genres.remove(id) }
                            })).toggleStyle(.checkbox)
                        }
                    }
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 10) {
                Text("Период").font(.system(size: 16, weight: .medium))
                Text("Вы можете отфильтровать список релизов по годам выпуска").font(.system(size: 14)).foregroundStyle(SmotriTheme.muted)
                HStack {
                    Picker("С", selection: $filter.fromYear) {
                        Text("Любой год").tag(Int?.none)
                        ForEach(years, id: \.self) { Text(String($0)).tag(Optional($0)) }
                    }
                    Picker("По", selection: $filter.toYear) {
                        Text("Любой год").tag(Int?.none)
                        ForEach(years, id: \.self) { Text(String($0)).tag(Optional($0)) }
                    }
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 10) {
                Text("Сортировка").font(.system(size: 16, weight: .medium))
                Text("Вы можете отсортировать список релизов по популярности или новизне").font(.system(size: 14)).foregroundStyle(SmotriTheme.muted)
                Picker("Сортировка", selection: $filter.popular) {
                    Text("По новизне").tag(false)
                    Text("По популярности").tag(true)
                }.labelsHidden().frame(maxWidth: 320)
                if filter.active { Button("Сбросить фильтры") { filter = CatalogFilter() }.buttonStyle(LibrixButtonStyle()) }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))
        }
    }

    private func load(reset: Bool) async {
        if !reset && loading { return }
        if let from = filter.fromYear, let to = filter.toYear, from > to {
            error = "Начальный год должен быть не позже конечного."
            return
        }
        let request = UUID()
        generation = request
        let page = reset ? 1 : currentPage + 1
        let snapshot = filter
        loading = true; error = nil
        defer { if generation == request { loading = false } }
        do {
            let response: FavoritesPage = try await AniAPI.fetch("/anime/catalog/releases", query: snapshot.query(page: page))
            guard !Task.isCancelled, generation == request, snapshot == filter else { return }
            if reset { items = response.data }
            else {
                var known = Set(items.map(\.id))
                items.append(contentsOf: response.data.filter { known.insert($0.id).inserted })
            }
            currentPage = response.meta.pagination.currentPage
            totalPages = response.meta.pagination.totalPages
        } catch {
            guard !Task.isCancelled, generation == request else { return }
            self.error = "Не удалось загрузить каталог. " + error.localizedDescription
        }
    }
}

private struct CatalogTaskKey: Hashable {
    let filter: CatalogFilter
    let reload: Int
}
