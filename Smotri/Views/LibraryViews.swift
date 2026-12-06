import SwiftUI

struct LibraryNavigationBar: View {
    @Binding var page: LibraryPage
    var onSelect: ((LibraryPage) -> Void)? = nil

    var body: some View {
        HStack(spacing: 4) {
            ForEach([LibraryPage.releases, .catalog, .favorites], id: \.self) { item in
                Button { page = item; onSelect?(item) } label: {
                    HStack(spacing: 8) {
                        LibrixIcon(name: item == .releases ? "view-column" : item == .catalog ? "folder-text-outline" : "star", size: 18)
                        Text(item.rawValue.uppercased()).font(.system(size: 12, weight: .medium)).tracking(1)
                    }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(page == item ? Color(white: 0.30) : .clear,
                                    in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct FeaturedReleaseView: View {
    let releases: [Release]
    let featured: Release
    var viewport: CGSize = CGSize(width: 1000, height: 680)
    var rememberedID: Binding<Int?> = .constant(nil)
    let openDetail: (Release) -> Void
    let open: (Release) -> Void
    @State private var selectedID: Int?
    @State private var scrollID: Int?

    private var selected: Release { releases.first { $0.id == (selectedID ?? rememberedID.wrappedValue) } ?? featured }
    private var selectedIndex: Int { releases.firstIndex { $0.id == selected.id } ?? 0 }
    private var posterSize: CGSize { SmotriTheme.carouselPoster(viewport) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 0) {
                Button { move(-1) } label: { Image(systemName: "arrow.left").font(.system(size: 22)) }
                    .buttonStyle(LibrixIconButtonStyle()).disabled(selectedIndex == 0)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(releases) { release in
                            CachedPoster(poster: PosterReference(CatalogTitleMetadata(release))) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                Rectangle().fill(SmotriTheme.surface)
                            }
                            .frame(width: posterSize.width, height: posterSize.height)
                            .clipped()
                            .overlay { Color.black.opacity(selected.id == release.id ? 0 : 0.75) }
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                            .gesture(TapGesture(count: 2).onEnded { open(release) }
                                .exclusively(before: TapGesture().onEnded { select(release.id) }))
                            .accessibilityLabel(release.name.main)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { select(release.id) }
                            .id(release.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .frame(height: posterSize.height)
                .scrollIndicators(.hidden)
                .scrollPosition(id: $scrollID, anchor: .leading)
                .onAppear { select(selected.id, animated: false) }
                .onChange(of: releases.map(\.id)) { _, ids in
                    guard let first = ids.first else { return }
                    select(ids.contains(selectedID ?? -1) ? selectedID ?? first : first, animated: false)
                }
                .onChange(of: scrollID) { _, id in
                    // A manual horizontal scroll must never leave the active poster offscreen.
                    if let id, let first = releases.firstIndex(where: { $0.id == id }) {
                        let visibleCount = max(1, Int((viewport.width * 0.90) / posterSize.width))
                        if selectedIndex < first || selectedIndex >= first + visibleCount {
                            selectedID = id
                            rememberedID.wrappedValue = id
                        }
                    }
                }
                Button { move(1) } label: { Image(systemName: "arrow.right").font(.system(size: 22)) }
                    .buttonStyle(LibrixIconButtonStyle()).disabled(selectedIndex + 1 >= releases.count)
            }
            .padding(.horizontal, -min(44, SmotriTheme.sideInset(viewport.width)))
            VStack(alignment: .leading, spacing: 4) {
                Text(selected.name.main).font(.system(size: 46, weight: .black)).lineLimit(1)
                if let english = selected.name.english, !english.isEmpty {
                    Text(english).font(.system(size: 16))
                }
                if !selected.genreNames.isEmpty {
                    Text(selected.genreNames.joined(separator: " | ")).font(.system(size: 14))
                }
                HStack(spacing: 4) {
                    BookmarkMenu(title: BookmarkTitle(id: selected.shikimori?.id.map { "shiki:\($0)" } ?? "liberty:\(selected.id)", source: "AniLiberty", sourceID: String(selected.id), title: selected.name.main, poster: selected.posterURL?.absoluteString, category: .planned))
                    if let number = selected.latestEpisodeNumber {
                        Text(episodeDisplayTitle(number)).font(.system(size: 14, weight: .black))
                            .padding(.horizontal, 12).frame(height: 36)
                            .background(SmotriTheme.accent, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .padding(.vertical, 8)
                if let description = selected.description, !description.isEmpty {
                    Text(description).font(.system(size: 16)).foregroundStyle(SmotriTheme.muted)
                        .lineSpacing(5)
                        .lineLimit(3).frame(maxHeight: 75, alignment: .topLeading)
                }
            }
            HStack(spacing: 4) {
                Button { open(selected) } label: { Text("СМОТРЕТЬ").tracking(1) }.buttonStyle(LibrixButtonStyle())
                Button { openDetail(selected) } label: { Text("РЕЛИЗ").tracking(1) }.buttonStyle(LibrixButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .onKeyPress(.return) { open(selected); return .handled }
        .onKeyPress(.space) { open(selected); return .handled }
    }

    private func move(_ step: Int) {
        let next = selectedIndex + step
        guard releases.indices.contains(next) else { return }
        select(releases[next].id)
    }

    private func select(_ id: Int, animated: Bool = true) {
        guard let index = releases.firstIndex(where: { $0.id == id }) else { return }
        selectedID = id
        rememberedID.wrappedValue = id
        let capacity = max(1, Int((viewport.width * 0.90) / posterSize.width))
        let first = max(0, min(index - capacity / 2, releases.count - capacity))
        if animated {
            withAnimation(.easeInOut(duration: 0.25)) { scrollID = releases[first].id }
        } else {
            scrollID = releases[first].id
        }
    }
}

struct LibrarySidebar: View {
    @Binding var page: LibraryPage

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("СМОТРИ", systemImage: "play.rectangle.fill")
                .font(.headline)
                .padding(.bottom, 24)
            ForEach(LibraryPage.allCases, id: \.self) { item in
                Button { page = item } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(page == item ? Color.white.opacity(0.12) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(18)
        .frame(width: 205)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(red: 0.06, green: 0.06, blue: 0.08))
    }
}

struct HistoryPage: View {
    let history: WatchHistory
    let openError: String?
    let open: (WatchHistoryTitle) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("История просмотров").font(.largeTitle.bold())
                Spacer()
                Button {
                    Task { await history.syncFromAniLiberty() }
                } label: {
                    Label("Обновить", systemImage: "arrow.clockwise")
                }
                .disabled(AniLibertyAccount.shared.token == nil)
            }
            if let error = openError ?? history.syncError {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            if history.entries.isEmpty {
                ContentUnavailableView("История пуста", systemImage: "clock.arrow.circlepath",
                                       description: Text("Здесь появятся просмотренные тайтлы."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 18, alignment: .top)], spacing: 22) {
                        ForEach(WatchHistoryTitle.group(history.entries)) { item in
                            Button { open(item) } label: {
                                HistoryCard(title: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SmotriTheme.background)
    }
}

struct HistoryCard: View {
    let title: WatchHistoryTitle
    private var item: WatchProgress { title.latest }

    private var poster: PosterReference {
        func url(_ item: WatchProgress) -> URL? {
            item.poster.flatMap { URL(string: $0, relativeTo: URL(string: "https://api.anilibria.app"))?.absoluteURL }
        }
        let aniLiberty = title.records.first { $0.releaseID > 0 && $0.poster != nil }
        return PosterReference(url: url(item), aniLibertyURL: aniLiberty.flatMap(url), title: item.title,
                               year: item.titleYear ?? aniLiberty?.titleYear,
                               shikimoriID: item.shikimoriID ?? aniLiberty?.shikimoriID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Rectangle()
                .fill(.clear)
                .frame(height: 200)
                .overlay {
                    CachedPoster(poster: poster) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Rectangle().fill(.white.opacity(0.08))
                            .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            Text(item.title).font(.headline).lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            Text("\(episodeDisplayTitle(item.episodeNumber)) · просмотрено \(item.completedEpisodeIDs.count)")
                .font(.caption).foregroundStyle(.secondary)
            if item.duration > 0 {
                ProgressView(value: min(max(item.position / item.duration, 0), 1))
            }
        }
    }
}

struct BookmarksPage: View {
    let account: AniLibertyAccount
    let viewport: CGSize
    let openError: String?
    let open: (BookmarkTitle) -> Void
    @State private var store = BookmarkStore.shared
    @State private var filter = BookmarkFilter.all
    @State private var query = ""
    @State private var showSettings = false
    @State private var sortByTitle = false
    @State private var hideWatched = false
    @State private var refreshing = false
    @State private var alerts = EpisodeAlerts.shared

    private var entries: [BookmarkTitle] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = store.items.filter {
            filter.includes($0.category) &&
            (!hideWatched || $0.category != .watched) &&
            (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term))
        }
        return sortByTitle ? filtered.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        } : filtered
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: viewport.width >= 1264 ? 6 : 4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Избранные релизы").font(.system(size: 20, weight: .medium))
                Text("Список ваших избранных релизов").font(.system(size: 14))
                    .foregroundStyle(SmotriTheme.muted)
            }
            .padding(.vertical, 16)

            if showSettings {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Показывать просмотренные релизы", isOn: Binding(
                        get: { !hideWatched }, set: { hideWatched = !$0 }
                    ))
                    Toggle("Сортировать по названию", isOn: $sortByTitle)
                }
                .toggleStyle(.switch)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))
            }

            HStack(spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Поиск по избранным релизам ...", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16))
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 48)
                .background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))

                Button {
                    Task { await refresh() }
                } label: {
                    HStack(spacing: 8) {
                        if refreshing { ProgressView().controlSize(.small) }
                        else { Image(systemName: "arrow.clockwise") }
                        Text("Обновить")
                    }
                    .font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 16).frame(height: 48)
                    .background(SmotriTheme.button, in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain).disabled(refreshing)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { showSettings.toggle() }
                } label: {
                    Label("Настройки", systemImage: "gearshape.fill")
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 16).frame(height: 48)
                        .background(showSettings ? Color.white.opacity(0.14) : SmotriTheme.button,
                                    in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(BookmarkFilter.options, id: \.self) { item in
                        Button {
                            filter = item
                            if item == .all || item == .category(.watched) { hideWatched = false }
                        } label: {
                            Text(item.title)
                                .font(.system(size: 14, weight: .medium))
                                .padding(.horizontal, 14)
                                .frame(height: 42)
                                .foregroundStyle(filter == item ? Color.white : SmotriTheme.muted)
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(filter == item ? Color.white : Color.clear).frame(height: 2)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(filter == item ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            Divider()

            if let error = openError ?? store.syncError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }

            if entries.isEmpty {
                ContentUnavailableView(query.isEmpty ? "Здесь пока пусто" : "Ничего не найдено",
                                       systemImage: query.isEmpty ? "star" : "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                        ForEach(entries) { item in
                            Button { open(item) } label: {
                                FavoritePosterCard(item: item, newEpisode: alerts.unread.first { $0.id == item.id }?.episode)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                ForEach(BookmarkCategory.allCases) { category in
                                    Button {
                                        store.set(item, category: category)
                                    } label: {
                                        if item.category == category {
                                            Label(category.rawValue, systemImage: "checkmark")
                                        } else { Text(category.rawValue) }
                                    }
                                }
                                Divider()
                                Button("Убрать из списка", role: .destructive) {
                                    store.set(item, category: nil)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .padding(.horizontal, SmotriTheme.sideInset(viewport.width))
        .padding(.bottom, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SmotriTheme.background)
        .task(id: YummyAnime.shared.isSignedIn) { await store.importYummyLists() }
        .task(id: account.token) { await store.importAniLibertyFavorites(account: account) }
    }

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await store.importYummyLists()
        await store.importAniLibertyFavorites(account: account)
        await alerts.check(store.items)
    }
}

/// Poster-only grid, with the title revealed on hover as in FavoritesRelease.vue.
private struct FavoritePosterCard: View {
    let item: BookmarkTitle
    let newEpisode: Double?
    @State private var hovering = false

    private var poster: PosterReference {
        let url = item.poster.flatMap(URL.init(string:))
        let shikimoriID = item.id.hasPrefix("shiki:") ? Int(item.id.dropFirst("shiki:".count)) : nil
        return PosterReference(url: url, aniLibertyURL: item.source == "AniLiberty" ? url : nil, shikimoriID: shikimoriID)
    }

    var body: some View {
        Color(white: 0.20)
            .aspectRatio(0.7, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    CachedPoster(poster: poster) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color(white: 0.20)
                            .overlay {
                                VStack(spacing: 8) {
                                    Image(systemName: "film").font(.title2)
                                    Text(item.title).font(.caption).lineLimit(3).multilineTextAlignment(.center)
                                }
                                .padding(8)
                                .foregroundStyle(.secondary)
                            }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                }
            }
            .overlay {
                if hovering {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.title).font(.system(size: 14, weight: .bold)).lineLimit(5)
                        Text(item.category.rawValue).font(.caption)
                        Text(item.source).font(.caption).foregroundStyle(SmotriTheme.muted)
                        Spacer(minLength: 0)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Color(white: 0.12).opacity(0.94))
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let newEpisode {
                    Text("Новая серия")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(SmotriTheme.accent, in: Capsule())
                        .padding(6)
                        .accessibilityLabel("Новая серия. " + episodeDisplayTitle(newEpisode))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .onHover { value in withAnimation(.easeInOut(duration: 0.15)) { hovering = value } }
            .accessibilityLabel(item.title)
            .accessibilityValue(item.category.rawValue)
            .help(item.title)
    }
}

struct FavoritesView: View {
    let account: AniLibertyAccount
    let open: (Release) -> Void
    @State private var items: [Release] = []
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Избранное").font(.largeTitle.bold())
                Spacer()
            }
            if account.token == nil {
                ContentUnavailableView("Войдите в AniLiberty", systemImage: "person.crop.circle", description: Text("Вход доступен в каталоге."))
            } else if loading {
                ProgressView("Загрузка избранного…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("Не удалось загрузить избранное", systemImage: "wifi.exclamationmark", description: Text(error))
            } else if items.isEmpty {
                ContentUnavailableView("Пока нет избранного", systemImage: "bookmark")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 135))], spacing: 18) {
                        ForEach(items) { item in
                            Button { open(item) } label: {
                                VStack(alignment: .leading) {
                                    CachedPoster(poster: PosterReference(CatalogTitleMetadata(item))) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: {
                                        Rectangle().fill(.white.opacity(0.08))
                                    }
                                    .frame(height: 180).clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                                    Text(item.name.main).lineLimit(2)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SmotriTheme.background)
        .task(id: account.token) {
            items = []
            error = nil
            guard account.token != nil else { loading = false; return }
            loading = true
            do {
                var page = 1
                repeat {
                    let result: FavoritesPage = try await account.favorites(page: page)
                    items.append(contentsOf: result.data)
                    if result.meta.pagination.currentPage >= result.meta.pagination.totalPages { break }
                    page += 1
                } while !Task.isCancelled
            } catch {
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}

