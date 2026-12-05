import SwiftUI
import AVKit
import AppKit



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
    @State private var animeGoAccount = AnimeGoAccount.shared
    @State private var showAnimeGoAccount = false
    @State private var animeGoError = false
    @State private var history = WatchHistory.shared
    @State private var historyError: String?
    @Environment(\.openURL) private var openURL
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @State private var searchResults: [GroupedSearchSuggestion] = []
    @State private var nativeSearchItems: [Release] = []
    @State private var searching = false
    @State private var searchWarnings: [String] = []
    @State private var catalogReload = 0
    @State private var catalogState = CatalogBrowserState()
    @State private var pageStack: [LibraryPage] = []
    @State private var selectedCatalogID: Int?
    @State private var selectedReleaseID: Int?
    @State private var route: DetailRoute?
    @State private var autoStart = false
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        if case let .yummy(title, parent) = route {
            UnifiedSourceDetailView(source: .yummy(title), autoStart: autoStart, onRelatedYummy: { next in
                autoStart = false
                route = .yummy(next, returnTo: .yummy(title, returnTo: parent))
            }, animeGo: uniqueMatch(animeGo, where: { matchesExternalTitles($0, title) }),
               liberty: uniqueMatch(nativeSearchItems, where: { matchesYummy($0, title) }),
               onLibraryPage: navigateFromPlayer) { autoStart = false; route = parent }
            .id("yummy:\(title.id)")
        } else if case let .animeGo(title) = route {
            UnifiedSourceDetailView(source: .animeGo(title), autoStart: autoStart,
                                    yummy: uniqueMatch(yummyItems, where: { matchesExternalTitles(title, $0) }),
                                    liberty: uniqueMatch(nativeSearchItems, where: { matches($0, title) }),
                                    onLibraryPage: navigateFromPlayer) { autoStart = false; route = nil }
                .id(title.id)
        } else if case let .release(selected) = route {
            ReleaseDetailView(release: selected, animeGo: uniqueMatch(animeGo, where: { matches(selected, $0) }),
                              yummyTitle: uniqueMatch(yummyItems, where: { matchesYummy(selected, $0) }),
                              autoStart: autoStart,
                              onLibraryPage: navigateFromPlayer,
                              onYummy: { route = .yummy($0, returnTo: .release(selected)) }) {
                autoStart = false
                route = nil
            }
        } else {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        LibraryNavigationBar(page: Binding(get: { page }, set: { navigate($0) }))
                        searchField
                            .zIndex(2)
                        HStack(spacing: 0) {
                            Button {
                                if page == .catalog { catalogReload += 1 }
                                else { Task { await load() } }
                            } label: { LibrixIcon(name: "refresh", size: 24).foregroundStyle(.white) }.help("Обновить")
                            Button { navigate(.history) } label: { Image(systemName: "clock.arrow.circlepath") }.help("История просмотров")
                            Menu {
                                Button("Настройки YummyAnime") { showYummySettings = true }
                            } label: { LibrixIcon(name: "settings", size: 24).foregroundStyle(.white) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .help("Настройки")
                            Menu {
                                Button("Аккаунт AniLiberty") { showAccount = true }
                                Button(animeGoAccount.hasSession ? "Аккаунт AnimeGO" : "Войти в AnimeGO") { showAnimeGoAccount = true }
                            } label: { LibrixIcon(name: "account", size: 24).foregroundStyle(.white) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                        .font(.system(size: 20))
                        .buttonStyle(LibrixIconButtonStyle(size: 38))
                    }
                    .frame(height: SmotriTheme.toolbarHeight)
                    .padding(.horizontal, SmotriTheme.sideInset(geometry.size.width))
                    .padding(.top, 22)
                    .zIndex(5)
                    switch page {
                    case .releases:
                        releaseWheel(viewport: geometry.size)
                    case .catalog:
                        LibrixCatalogPage(viewport: geometry.size, reload: catalogReload,
                                          state: catalogState, selectedID: $selectedCatalogID) { release in
                            autoStart = false; route = .release(release)
                        }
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
                .overlayPreferenceValue(SearchFieldBounds.self) { anchor in
                    GeometryReader { proxy in
                        if let anchor, searchFocused, (!searchResults.isEmpty || !searchWarnings.isEmpty), search.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 {
                            let rect = proxy[anchor]
                            suggestionList
                                .frame(width: rect.width, height: min(384, CGFloat(searchResults.count) * 64 + (searchWarnings.isEmpty ? 0 : 48)))
                                .offset(x: rect.minX, y: rect.maxY + 4)
                        }
                    }
                }
            }
            .background(SmotriTheme.background)
            .background(BackSwipeHandler(enabled: page != .releases && !pageStack.isEmpty && !searchFocused) {
                if let previous = pageStack.popLast() { page = previous }
            })
            .task(id: search + "\u{0}" + String(animeGoAccount.revision)) { await updateSearch() }
            .sheet(isPresented: $showYummySettings) { YummySettingsView(service: yummy) }
            .sheet(isPresented: $showAccount) { AccountView(account: account) }
            .sheet(isPresented: $showAnimeGoAccount) { AnimeGoNativeLoginSheet(account: animeGoAccount) }
            .task(id: account.token) {
                await history.syncFromAniLiberty()
            }
        }
    }

    private func navigateFromPlayer(_ destination: LibraryPage) {
        autoStart = false
        route = nil
        search = ""
        navigate(destination)
    }

    private func navigate(_ destination: LibraryPage) {
        guard page != destination else { return }
        pageStack.append(page)
        if pageStack.count > 30 { pageStack.removeFirst() }
        page = destination
        searchFocused = false
        search = ""
    }

    private func releaseWheel(viewport: CGSize) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if loading && releases.isEmpty {
                    ProgressView("Загрузка релизов…")
                } else if let error, releases.isEmpty {
                    ContentUnavailableView("Не удалось загрузить релизы", systemImage: "wifi.exclamationmark",
                                           description: Text(error))
                    Button("Повторить") { Task { await load() } }
                } else if let featured = releases.first {
                    FeaturedReleaseView(releases: releases, featured: featured, viewport: viewport, rememberedID: $selectedReleaseID, openDetail: {
                        autoStart = false; route = .release($0)
                    }) {
                        autoStart = true
                        route = .release($0)
                    }
                }
            }
            .padding(.horizontal, SmotriTheme.sideInset(viewport.width))
            .padding(.vertical, 15)
            .frame(maxWidth: .infinity, minHeight: max(0, viewport.height - SmotriTheme.toolbarHeight - 22 - 30), alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .background(SmotriTheme.background)
        .task(id: yummy.revision) { await load() }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            TextField("Название или ссылка AnimeGO ...", text: $search)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .focused($searchFocused)
                .onSubmit { if let first = searchResults.first { openSuggestion(first) } }
            if searching {
                ProgressView().controlSize(.small)
            }
            if !search.isEmpty {
                Button { search = ""; searchResults = [] } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))
        .anchorPreference(key: SearchFieldBounds.self, value: .bounds) { $0 }
    }

    private var suggestionList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if !searchWarnings.isEmpty {
                    HStack(spacing: 8) {
                        Text(searchWarnings.joined(separator: " · "))
                            .font(.system(size: 12)).foregroundStyle(.orange)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(searchWarnings.joined(separator: "\n"), forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.plain)
                        .help("Скопировать диагностику поиска")
                    }
                    .padding(.horizontal, 12).frame(height: 48)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(searchResults) { result in
                    Button { openSuggestion(result) } label: {
                        HStack(spacing: 16) {
                            AsyncImage(url: result.primary.presentation.posterURL) { image in
                                image.resizable().scaledToFill()
                            } placeholder: { Circle().fill(Color(white: 0.25)) }
                            .frame(width: 40, height: 40).clipShape(Circle())
                            VStack(alignment: .leading, spacing: 4) {
                                Text(result.primary.presentation.title).font(.system(size: 16)).lineLimit(1)
                                if let subtitle = result.primary.presentation.subtitle {
                                    Text(subtitle).font(.system(size: 14)).foregroundStyle(SmotriTheme.muted).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            Text(result.providersLabel)
                                .font(.system(size: 11)).foregroundStyle(SmotriTheme.muted)
                        }
                        .padding(.horizontal, 16).frame(height: 64)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 4))
        .shadow(color: .black.opacity(0.55), radius: 8, y: 4)
    }

    private func openSuggestion(_ suggestion: GroupedSearchSuggestion) {
        autoStart = false
        route = suggestion.playbackPrimary.route
        searchFocused = false
        search = ""
        searchResults = []
    }

    private func updateSearch() async {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        searchResults = []
        searchWarnings = []
        searching = false
        guard term.count >= 3 else { return }
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        searching = true
        if let page = AnimeGoSearch.directTitleURL(term) {
            do {
                let title = try await AnimeGoSearch.title(at: page)
                guard !Task.isCancelled, term == search.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                nativeSearchItems = []
                yummyItems = []
                animeGo = [title]
                searchResults = groupedSearchSuggestions([.animeGo(title)], query: title.title)
            } catch {
                guard !Task.isCancelled, term == search.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                searchWarnings = ["AnimeGo: " + CatalogNetwork.diagnosticCode(error)]
            }
            searching = false
            return
        }
        async let liberty = loadLiberty(term)
        async let go = loadAnimeGo(term)
        async let yummyResult = loadYummy(term)
        let (first, second, third) = await (liberty, go, yummyResult)
        guard !Task.isCancelled, term == search.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        nativeSearchItems = (try? first.get()) ?? []
        animeGo = (try? second.get()) ?? []
        yummyItems = (try? third.get()) ?? []
        func warning<T>(_ provider: String, _ result: Result<T, Error>) -> String? {
            guard case .failure(let error) = result else { return nil }
            return provider + ": " + CatalogNetwork.diagnosticCode(error)
        }
        searchWarnings = [warning("AniLiberty", first), warning("AnimeGo", second), warning("YummyAnime", third)].compactMap { $0 }
        searchResults = groupedSearchSuggestions(nativeSearchItems.map(SearchSuggestion.liberty)
            + animeGo.map(SearchSuggestion.animeGo) + yummyItems.map(SearchSuggestion.yummy), query: term)
        searching = false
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
        loading = true
        error = nil
        let result = await loadLiberty("")
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let values): releases = values
        case .failure(let failure): error = failure.localizedDescription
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
                values = try await AniAPI.searchReleases(query)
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



private extension SearchSuggestion {
    var route: DetailRoute {
        switch self {
        case .liberty(let value): .release(value)
        case .animeGo(let value): .animeGo(value)
        case .yummy(let value): .yummy(value, returnTo: nil)
        }
    }
}


private struct SearchFieldBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}


private struct AnimeGoNativeLoginSheet: View {
    let account: AnimeGoAccount
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Аккаунт AnimeGO").font(.title2.bold())
            if account.hasSession {
                Label("Сессия приложения сохранена", systemImage: "person.crop.circle.badge.checkmark")
                Text("Доступ к отдельным тайтлам проверяется сервером при запросах.").font(.caption)
            } else {
                Text("Вход через форму animego.me. Пароль не сохраняется.")
                    .foregroundStyle(.secondary)
                TextField("Логин или электронная почта", text: $username)
                    .textFieldStyle(.roundedBorder)
                    .disabled(account.busy)
                SecureField("Пароль", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .disabled(account.busy)
            }
            if !account.status.isEmpty {
                Text(account.status).font(.caption).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if account.busy {
                    ProgressView().controlSize(.small)
                } else if account.hasSession {
                    Button("Удалить локальную сессию", role: .destructive) { account.logout() }
                } else {
                    Button("Проверить доступность входа") {
                        Task { await account.checkLoginAvailability() }
                    }
                    Button("Войти") {
                        let entered = password
                        password = ""
                        Task { await account.login(username: username, password: entered) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                }
                Spacer()
                Button("Закрыть") { dismiss() }.disabled(account.busy)
            }
            Text("Вход в обычном браузере не авторизует Smotri. Если сервис требует подтверждение в браузере, приложение остановит запрос.")
                .font(.caption).foregroundStyle(.secondary)
            Link("Открыть сайт AnimeGO", destination: URL(string: "https://animego.me/")!)
                .font(.caption)
        }
        .padding(24)
        .frame(width: 440)
        .interactiveDismissDisabled(account.busy)
        .onDisappear { password = "" }
    }
}
