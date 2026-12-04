import SwiftUI

struct LibraryNavigationBar: View {
    @Binding var page: LibraryPage
    var onSelect: ((LibraryPage) -> Void)? = nil

    var body: some View {
        HStack(spacing: 4) {
            ForEach([LibraryPage.releases, .catalog, .favorites], id: \.self) { item in
                Button { page = item; onSelect?(item) } label: {
                    Label(item.rawValue, systemImage: item.icon)
                        .font(.system(size: 14, weight: .bold))
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(page == item ? Color.white.opacity(0.10) : .clear,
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
    let openDetail: (Release) -> Void
    let open: (Release) -> Void
    @State private var selectedID: Int?

    private var selected: Release { releases.first { $0.id == selectedID } ?? featured }
    private var selectedIndex: Int { releases.firstIndex { $0.id == selected.id } ?? 0 }
    private var posterSize: CGSize { SmotriTheme.carouselPoster(viewport) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(releases) { release in
                            AsyncImage(url: release.posterURL) { image in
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
                                .exclusively(before: TapGesture().onEnded { selectedID = release.id }))
                            .accessibilityLabel(release.name.main)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { selectedID = release.id }
                            .id(release.id)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: selectedID) { _, id in if let id { withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) } } }
            }
            .overlay(alignment: .leading) {
                Button { move(-1) } label: { Image(systemName: "arrow.left").font(.system(size: 22)) }
                    .buttonStyle(LibrixIconButtonStyle()).disabled(selectedIndex == 0)
                    .offset(x: -43)
            }
            .overlay(alignment: .trailing) {
                Button { move(1) } label: { Image(systemName: "arrow.right").font(.system(size: 22)) }
                    .buttonStyle(LibrixIconButtonStyle()).disabled(selectedIndex + 1 >= releases.count)
                    .offset(x: 43)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(selected.name.main).font(.system(size: 45, weight: .black)).lineLimit(1)
                if let english = selected.name.english, !english.isEmpty {
                    Text(english).font(.system(size: 16))
                }
                HStack(spacing: 4) {
                    BookmarkMenu(title: BookmarkTitle(id: selected.shikimori?.id.map { "shiki:\($0)" } ?? "liberty:\(selected.id)", source: "AniLiberty", sourceID: String(selected.id), title: selected.name.main, poster: selected.posterURL?.absoluteString, category: .planned))
                    if let episode = selected.episodes?.max(by: { $0.ordinal < $1.ordinal }) {
                        Text("Серия \(episode.ordinal.formatted())").font(.system(size: 14, weight: .black))
                            .padding(.horizontal, 12).frame(height: 36)
                            .background(SmotriTheme.accent, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .padding(.vertical, 8)
                if let description = selected.description, !description.isEmpty {
                    Text(description).font(.system(size: 14)).foregroundStyle(SmotriTheme.muted)
                        .lineLimit(3).frame(maxHeight: 75, alignment: .topLeading)
                }
            }
            HStack(spacing: 4) {
                Button("Смотреть") { open(selected) }.buttonStyle(LibrixButtonStyle())
                Button("Релиз") { openDetail(selected) }.buttonStyle(LibrixButtonStyle())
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
        selectedID = releases[next].id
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
    let open: (WatchProgress) -> Void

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
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 18)], spacing: 22) {
                        ForEach(history.entries) { item in
                            Button { open(item) } label: {
                                HistoryCard(item: item)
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
    let item: WatchProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            AsyncImage(url: item.poster.flatMap {
                URL(string: $0, relativeTo: URL(string: "https://api.anilibria.app"))?.absoluteURL
            }) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(.white.opacity(0.08))
                    .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
            }
            .frame(height: 200)
            .frame(maxWidth: .infinity)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(item.title).font(.headline).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Серия \(item.episodeNumber.formatted()) · просмотрено \(item.completedEpisodeIDs.count)")
                .font(.caption).foregroundStyle(.secondary)
            if item.duration > 0 {
                ProgressView(value: min(max(item.position / item.duration, 0), 1))
            }
        }
    }
}

struct BookmarksPage: View {
    let account: AniLibertyAccount
    let openRelease: (Release) -> Void
    let open: (BookmarkTitle) -> Void
    @State private var store = BookmarkStore.shared
    @State private var category: BookmarkCategory = .favorites

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Мои списки").font(.largeTitle.bold())
                Spacer()
            }
                Picker("Категория", selection: $category) {
                    ForEach(BookmarkCategory.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                Text("Категории хранятся на этом Mac; связанные тайтлы YummyAnime синхронизируются с аккаунтом.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = store.syncError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
                let entries = store.items.filter { $0.category == category }
                if entries.isEmpty {
                    ContentUnavailableView("Здесь пока пусто", systemImage: "bookmark")
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 18)], spacing: 18) {
                            ForEach(entries) { item in
                                Button { open(item) } label: {
                                    VStack(alignment: .leading) {
                                        AsyncImage(url: item.poster.flatMap(URL.init(string:))) { image in
                                            image.resizable().scaledToFill()
                                        } placeholder: {
                                            Rectangle().fill(.white.opacity(0.08))
                                        }
                                        .frame(height: 180).clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 9))
                                        Text(item.title).lineLimit(2)
                                        Text(item.source).font(.caption).foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SmotriTheme.background)
        .task(id: YummyAnime.shared.isSignedIn) {
            await store.importYummyLists()
        }
        .task(id: account.token) {
            await store.importAniLibertyFavorites(account: account)
        }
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
                                    AsyncImage(url: item.posterURL) { image in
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

