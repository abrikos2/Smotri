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

private enum SourceAccountSheet: String, Identifiable {
    case aniLiberty, animeGo, yummyAnime, playbackSettings

    var id: String { rawValue }
}

struct AniLibertyView: View {
    @State private var page: LibraryPage = .releases
    @State private var releases: [Release] = []
    @State private var animeGo: [AnimeGoTitle] = []
    @State private var yummy = YummyAnime.shared
    @State private var yummyItems: [YummyTitle] = []
    @State private var yummyError: String?
    @State private var account = AniLibertyAccount.shared
    @State private var animeGoAccount = AnimeGoAccount.shared
    @State private var sourceAccountSheet: SourceAccountSheet?
    @State private var alerts = EpisodeAlerts.shared
    @State private var showingAlerts = false
    @State private var animeGoError = false
    @State private var history = WatchHistory.shared
    @State private var historyError: String?
    @State private var historyOpenRequest = UUID()
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @State private var searchResults: [GroupedSearchSuggestion] = []
    @State private var nativeSearchItems: [Release] = []
    @State private var searching = false
    @State private var searchWarnings: [String] = []
    @State private var catalogReload = 0
    @State private var cacheRevision = 0
    @State private var releaseRequest = UUID()
    @State private var catalogState = CatalogBrowserState()
    @State private var pageStack: [LibraryPage] = []
    @State private var selectedCatalogID: Int?
    @State private var feedSelection: FeedSelection?
    @State private var visibleRows: [FeedRow: [String]] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animeUpdates: [FeedTitle] = []
    @State private var yummyUpdates: [FeedTitle] = []
    @State private var feedFilter: PlaybackProviderID?
    @State private var feedWarnings: [String] = []
    @State private var route: DetailRoute?
    @State private var autoStart = false
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        if case let .yummy(title, parent) = route {
            UnifiedSourceDetailView(source: .yummy(title), autoStart: autoStart, returnsToHistory: autoStart && page == .history, onRelatedYummy: { next in
                autoStart = false
                route = .yummy(next, returnTo: .yummy(title, returnTo: parent))
            }, animeGo: uniqueMatch(animeGo, where: { matchesExternalTitles($0, title) }),
               liberty: uniqueMatch(nativeSearchItems, where: { matchesYummy($0, title) }),
               onLibraryPage: navigateFromPlayer) { autoStart = false; route = parent }
            .id("yummy:\(title.id)")
        } else if case let .animeGo(title) = route {
            UnifiedSourceDetailView(source: .animeGo(title), autoStart: autoStart, returnsToHistory: autoStart && page == .history,
                                    yummy: uniqueMatch(yummyItems, where: { matchesExternalTitles(title, $0) }),
                                    liberty: uniqueMatch(nativeSearchItems, where: { matches($0, title) }),
                                    onLibraryPage: navigateFromPlayer) { autoStart = false; route = nil }
                .id(title.id)
        } else if case let .release(selected) = route {
            ReleaseDetailView(release: selected, animeGo: uniqueMatch(animeGo, where: { matches(selected, $0) }),
                              yummyTitle: uniqueMatch(yummyItems, where: { matchesYummy(selected, $0) }),
                              autoStart: autoStart,
                              returnsToHistory: autoStart && page == .history,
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
                                else if page == .history { Task { await history.syncAll() } }
                                else { Task { await load() } }
                            } label: { LibrixIcon(name: "refresh", size: 24).foregroundStyle(.white) }.help("Обновить")
                            Button { navigate(.history) } label: { Image(systemName: "clock.arrow.circlepath") }.help("История просмотров")
                            Button { showingAlerts.toggle() } label: {
                                Image(systemName: alerts.unread.isEmpty ? "bell" : "bell.badge.fill")
                                    .foregroundStyle(.white)
                            }
                            .accessibilityLabel("Уведомления о новых сериях")
                            .accessibilityValue(String(alerts.unread.count))
                            .help("Уведомления о новых сериях")
                            .popover(isPresented: $showingAlerts) { episodeAlertsPopover }
                            Menu {
                                Button("AniLiberty") { sourceAccountSheet = .aniLiberty }
                                Button("AnimeGO") { sourceAccountSheet = .animeGo }
                                Button("YummyAnime") { sourceAccountSheet = .yummyAnime }
                                Divider()
                                Button { sourceAccountSheet = .playbackSettings } label: {
                                    Label("Настройки", systemImage: "gearshape")
                                }
                            } label: { LibrixIcon(name: "account", size: 24).opacity(0) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .overlay { LibrixIcon(name: "account", size: 24).foregroundStyle(.white).allowsHitTesting(false) }
                            .accessibilityLabel("Аккаунты и настройки источников")
                            .help("Аккаунты и настройки источников")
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
                        HistoryPage(history: history, openError: historyError, inset: SmotriTheme.sideInset(geometry.size.width)) { item in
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
            .environment(\.posterCacheRevision, cacheRevision)
            .background(BackSwipeHandler(enabled: page != .releases && !pageStack.isEmpty && !searchFocused) {
                if let previous = pageStack.popLast() { page = previous }
            })
            .task(id: search + "\u{0}" + String(animeGoAccount.revision) + ":" + String(cacheRevision)) {
                await updateSearch()
            }
            .sheet(item: $sourceAccountSheet) { source in
                switch source {
                case .aniLiberty:
                    AccountView(account: account)
                case .animeGo:
                    AnimeGoNativeLoginSheet(account: animeGoAccount)
                case .yummyAnime:
                    YummySettingsView(service: yummy)
                case .playbackSettings:
                    PlaybackSettingsSheet(onClearCache: clearCache)
                }
            }
            .task(id: [account.sessionID ?? "", String(yummy.revision), String(animeGoAccount.revision)]) {
                await history.syncAll()
            }
        }
    }

    private var episodeAlertsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Новые серии").font(.headline)
            if alerts.unread.isEmpty {
                Text("Нет новых серий в избранном").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(alerts.unread) { alert in
                            Button {
                                guard let bookmark = BookmarkStore.shared.items.first(where: { $0.id == alert.id }) else { return }
                                showingAlerts = false
                                Task { await openBookmark(bookmark) }
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(alert.title).fontWeight(.semibold)
                                    Text([episodeDisplayTitle(alert.episode), alert.service].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
            Divider()
            HStack {
                Button("Проверить") { Task { await alerts.check(BookmarkStore.shared.items) } }
                    .disabled(alerts.checking)
                Spacer()
                Button("Настройки") {
                    showingAlerts = false
                    sourceAccountSheet = .playbackSettings
                }
            }
        }
        .padding(16)
        .frame(width: 310)
    }

    private func clearCache() async throws {
        try await PosterCache.shared.clear()
        CatalogPlaybackProvider.clearCache()
        AnimeGoSearch.clearDescriptionCache()
        AnimeGoAccount.shared.clearResponseCache()
        URLCache.shared.removeAllCachedResponses()
        catalogState.clearCache()
        catalogReload += 1
        cacheRevision += 1
        releaseRequest = UUID()
        releases = []
        animeUpdates = []
        yummyUpdates = []
        feedWarnings = []
        feedSelection = nil
        loading = false
        error = nil
        searchResults = []
        searchWarnings = []
        nativeSearchItems = []
        animeGo = []
        yummyItems = []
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
        feedSelection = nil
        searchFocused = false
        search = ""
    }

    private var feed: [FeedTitle] {
        let liberty = releases.map { FeedTitle(.liberty($0)) }
        switch feedFilter {
        case .aniLiberty: return liberty
        case .animeGo: return animeUpdates
        case .yummy: return yummyUpdates
        default: return FeedTitle.interleaved([liberty, animeUpdates, yummyUpdates])
        }
    }

    private func showFeedTitle(_ item: FeedTitle, play: Bool) {
        if let source = item.source {
            let request = UUID()
            historyOpenRequest = request
            let origin = page
            Task {
                let ready = await source.enrichedSource()
                guard historyOpenRequest == request, page == origin, route == nil else { return }
                autoStart = play
                route = ready.route
            }
        } else if let history = item.history {
            Task { await openHistory(history, play: play) }
        }
    }

    private func releaseWheel(viewport: CGSize) -> some View {
        let current = feed
        let titles = history.visibleTitles
        let continuing = titles.filter { $0.latest.position > 0 }.map { FeedTitle(history: $0) }
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Новые релизы").font(.system(size: 20, weight: .medium))
                        Spacer()
                        if loading { ProgressView().controlSize(.small) }
                        Picker("Источник", selection: $feedFilter) {
                            Text("Все").tag(nil as PlaybackProviderID?)
                            ForEach([PlaybackProviderID.aniLiberty, .animeGo, .yummy], id: \.rawValue) { provider in
                                Text(provider.rawValue).tag(Optional(provider))
                            }
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                    .id(FeedRow.updates)
                    .onChange(of: feedFilter) { _, _ in feedSelection = nil }
                    if !current.isEmpty {
                        FeaturedReleaseView(releases: current, viewport: viewport, row: .updates, selection: $feedSelection,
                                            openDetail: { showFeedTitle($0, play: false) }, open: { showFeedTitle($0, play: true) })
                    } else if !loading {
                        ContentUnavailableView("Нет обновлений", systemImage: "rectangle.stack",
                            description: Text(feedFilter == .yummy && !yummy.hasKey ? "Добавьте ключ YummyAnime в настройках." : error ?? "Попробуйте обновить список."))
                    }
                    if !feedWarnings.isEmpty {
                        Text("Не удалось обновить " + feedWarnings.joined(separator: ", ")).foregroundStyle(SmotriTheme.muted)
                    }
                    if !continuing.isEmpty {
                        Text("Недавно просмотренные").font(.system(size: 20, weight: .medium)).padding(.top, 12).id(FeedRow.recent)
                        FeaturedReleaseView(releases: continuing, viewport: viewport, row: .recent, selection: $feedSelection,
                                            openDetail: { showFeedTitle($0, play: false) }, open: { showFeedTitle($0, play: true) })
                        if let historyError { Text(historyError).foregroundStyle(SmotriTheme.muted) }
                    }
                    RecommendationShelf(history: titles, viewport: viewport, selection: $feedSelection,
                                        play: { autoStart = true; route = .release($0) }) { autoStart = false; route = .release($0) }
                        .id(titles.map(\.id))
                        .padding(.vertical, 12)
                        .id(FeedRow.recommendations)
                }
                .padding(.horizontal, SmotriTheme.sideInset(viewport.width))
                .padding(.vertical, 15)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .background(SmotriTheme.background)
            .environment(\.visibleFeedRows, visibleRows)
            .onPreferenceChange(VisibleFeedRows.self) { visibleRows = $0 }
            .onChange(of: feedSelection?.row) { _, selection in
                guard let selection else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    reader.scrollTo(selection, anchor: .top)
                }
            }
            .task(id: [yummy.revision, cacheRevision]) { await load() }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            TextField("Поиск аниме", text: $search)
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
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(searchResults) { result in
                    Button { openSuggestion(result) } label: {
                        HStack(spacing: 16) {
                            CachedPoster(poster: PosterReference(result.primary.metadata,
                                preferredAniLibertyURL: result.members.first { $0.provider == .aniLiberty }?.metadata.posterURL)) { image in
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
            if provider == "AnimeGo", let hint = CatalogNetwork.animeGoNetworkHint(error) { return hint }
            return provider + ": не удалось выполнить поиск."
        }
        searchWarnings = [warning("AniLiberty", first), warning("AnimeGo", second), warning("YummyAnime", third)].compactMap { $0 }
        searchResults = groupedSearchSuggestions(nativeSearchItems.map(SearchSuggestion.liberty)
            + animeGo.map(SearchSuggestion.animeGo) + yummyItems.map(SearchSuggestion.yummy), query: term)
        searching = false
    }

    private func openBookmark(_ item: BookmarkTitle) async {
        autoStart = false
        do {
            route = try await item.resolvedSource().route
            alerts.markRead(item.id)
            historyError = nil
        } catch {
            historyError = "Не удалось открыть тайтл: \(error.localizedDescription)"
        }
    }

    private func openHistory(_ title: WatchHistoryTitle, play: Bool = true) async {
        let origin = page
        let request = UUID()
        historyOpenRequest = request
        var failure: Error?
        for item in title.records {
            do {
                let destination = try await item.resolvedSource().route
                guard historyOpenRequest == request, page == origin, route == nil else { return }
                historyError = nil
                autoStart = play
                route = destination
                return
            } catch {
                guard historyOpenRequest == request, page == origin, route == nil else { return }
                failure = error
            }
        }
        if let failure { historyError = "Не удалось открыть сохранённый релиз: \(failure.localizedDescription)" }
    }

    private func load() async {
        let request = UUID()
        releaseRequest = request
        loading = true
        error = nil
        defer { if releaseRequest == request { loading = false } }
        async let go = try? AnimeGoSearch.updates()
        async let videos = try? yummy.updates()
        let result = await loadLiberty("")
        guard !Task.isCancelled, releaseRequest == request else { return }
        switch result {
        case .success(let values): releases = values
        case .failure(let failure): error = failure.localizedDescription
        }
        let (g, y) = await (go, videos)
        guard !Task.isCancelled, releaseRequest == request else { return }
        feedWarnings = []
        if error != nil { feedWarnings.append("AniLiberty") }
        if let g { animeUpdates = g } else { feedWarnings.append("AnimeGo") }
        if let y { yummyUpdates = y } else { feedWarnings.append("YummyAnime") }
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
                Label("Вы вошли в AnimeGo", systemImage: "person.crop.circle.badge.checkmark")
                Text("Доступ к отдельным тайтлам проверяется сервером при запросах.").font(.caption)
            } else {
                Text("Вход через форму animego.me. Сессия сохраняется в приложении.")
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
            Link("Открыть сайт AnimeGO", destination: URL(string: "https://animego.me/")!)
                .font(.caption)
        }
        .padding(24)
        .frame(width: 440)
        .interactiveDismissDisabled(account.busy)
        .onDisappear { password = "" }
    }
}
