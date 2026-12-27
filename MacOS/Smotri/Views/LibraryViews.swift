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

enum FeedRow: Hashable, CaseIterable { case updates, recent, recommendations }

struct FeedSelection: Equatable {
    let row: FeedRow
    let id: String

    static func adjacentRow(from row: FeedRow, step: Int, column: Int,
                            visible: [FeedRow: [String]]) -> Self? {
        let rows = FeedRow.allCases.filter { visible[$0]?.isEmpty == false }
        guard let index = rows.firstIndex(of: row), rows.indices.contains(index + step) else { return nil }
        let target = rows[index + step]
        guard let ids = visible[target], !ids.isEmpty else { return nil }
        return Self(row: target, id: ids[min(max(column, 0), ids.count - 1)])
    }
}

struct VisibleFeedRows: PreferenceKey {
    static let defaultValue: [FeedRow: [String]] = [:]
    static func reduce(value: inout [FeedRow: [String]], nextValue: () -> [FeedRow: [String]]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

extension EnvironmentValues {
    @Entry var visibleFeedRows: [FeedRow: [String]] = [:]
    @Entry var expandedFeedTitle: Binding<FeedSelection?> = .constant(nil)
    @Entry var rowOffsets: Binding<[FeedRow: String]> = .constant([:])
    @Entry var editingSearch = false
}

struct FeaturedReleaseView: View {
    let releases: [FeedTitle]
    let viewport: CGSize
    let row: FeedRow
    @Binding var selection: FeedSelection?
    let openDetail: (FeedTitle) -> Void
    let open: (FeedTitle) -> Void
    var reachedEnd: (() -> Void)? = nil
    @Environment(\.expandedFeedTitle) private var expanded
    @Environment(\.rowOffsets) private var offsets
    @Environment(\.editingSearch) private var editingSearch
    @State private var scrollID: String?
    @State private var hoveredID: String?
    @FocusState private var keyboardFocus: Bool
    @Environment(\.visibleFeedRows) private var visibleRows
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeID: String? { selection?.row == row ? selection?.id : nil }
    private var selectedIndex: Int? { releases.firstIndex { $0.id == activeID } }
    private var selected: FeedTitle? {
        guard expanded.wrappedValue == selection else { return nil }
        return selectedIndex.map { releases[$0] }
    }
    private var visibleSelection: Int? {
        guard let index = selectedIndex, (firstIndex..<(firstIndex + visibleCount)).contains(index) else { return nil }
        return index
    }
    private var currentIndex: Int { visibleSelection ?? firstIndex }
    private var posterSize: CGSize {
        let width = min(190, max(138, viewport.width * 0.125))
        return CGSize(width: width, height: width * 1.48)
    }
    private var firstIndex: Int { releases.firstIndex { $0.id == scrollID } ?? 0 }
    private var visibleCount: Int {
        let inset = max(0, SmotriTheme.sideInset(viewport.width) - 44)
        return max(1, Int((viewport.width - 2 * inset - 88) / posterSize.width))
    }
    private var animation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.2) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 0) {
                arrow(-1)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(releases) { item in
                            poster(item).id(item.id)
                                .onScrollVisibilityChange(threshold: 0.6) { visible in
                                    if visible, item.id == releases.last?.id { reachedEnd?() }
                                }
                                // The stack orders its direct children, outside the identity wrapper.
                                .zIndex(activeID == item.id ? 2 : hoveredID == item.id ? 1 : 0)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, 12)
                }
                .frame(height: posterSize.height + 24)
                .scrollIndicators(.hidden)
                .scrollPosition(id: $scrollID, anchor: .leading)
                .onChange(of: scrollID) { _, value in
                    if let value { offsets.wrappedValue[row] = value }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .idle, activeID != nil, visibleSelection == nil {
                        selection = nil
                        expanded.wrappedValue = nil
                    }
                }
                .onChange(of: visibleCount) { _, _ in revealSelection() }
                .onChange(of: releases.map(\.id)) { _, ids in
                    if let activeID, !ids.contains(activeID) { selection = nil; expanded.wrappedValue = nil }
                    if let scrollID, !ids.contains(scrollID) { self.scrollID = ids.first }
                }
                arrow(1)
            }
            .padding(.horizontal, -min(44, SmotriTheme.sideInset(viewport.width)))
            if let selected {
                FeaturedInformation(item: selected)
                    .id(selected.id)
                    .transition(.opacity)
                HStack(spacing: 6) {
                    if !selected.isAnnouncement {
                        Button { open(selected) } label: {
                            Text(selected.history == nil ? "СМОТРЕТЬ" : "ПРОДОЛЖИТЬ").tracking(1)
                        }.buttonStyle(LibrixButtonStyle())
                    }
                    Button { openDetail(selected) } label: { Text("РЕЛИЗ").tracking(1) }.buttonStyle(LibrixButtonStyle())
                    Button { withAnimation(animation) { expanded.wrappedValue = nil } } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(LibrixIconButtonStyle(size: 36)).help("Свернуть описание")
                        .accessibilityLabel("Свернуть описание")
                    Spacer()
                    verticalArrow(-1)
                    verticalArrow(1)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .preference(key: VisibleFeedRows.self, value: [row: releases.dropFirst(firstIndex).prefix(visibleCount).map(\.id)])
        .focusable().focused($keyboardFocus).focusEffectDisabled()
        .onChange(of: selection?.row) { _, target in
            if target == row && !editingSearch { keyboardFocus = true }
        }
        .onAppear {
            if let saved = offsets.wrappedValue[row], releases.contains(where: { $0.id == saved }) { scrollID = saved }
            revealSelection()
            if !editingSearch && (activeID != nil || (row == .updates && selection == nil)) { keyboardFocus = true }
        }
        .onKeyPress(.upArrow) { moveVertically(-1); return .handled }
        .onKeyPress(.downArrow) { moveVertically(1); return .handled }
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .onKeyPress(.return) {
            guard releases.indices.contains(currentIndex) else { return .ignored }
            let item = releases[currentIndex]
            if item.isAnnouncement { openDetail(item) } else { open(item) }
            return .handled
        }
        .onKeyPress(.space) {
            guard releases.indices.contains(currentIndex) else { return .ignored }
            select(releases[currentIndex])
            return .handled
        }
        .onKeyPress(.escape) {
            guard activeID != nil else { return .ignored }
            withAnimation(animation) {
                if expanded.wrappedValue == nil { selection = nil }
                expanded.wrappedValue = nil
            }
            return .handled
        }
    }

    private func poster(_ item: FeedTitle) -> some View {
        let active = activeID == item.id
        let lifted = active || (visibleSelection == nil && hoveredID == item.id)
        return CachedPoster(poster: item.poster) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            SmotriTheme.surface.overlay { Text(item.title).font(.caption).lineLimit(4).padding(10) }
        }
        .frame(width: posterSize.width, height: posterSize.height)
        .clipped()
        .overlay { Color.black.opacity(visibleSelection != nil && !lifted ? 0.52 : 0) }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .shadow(color: .black.opacity(lifted ? 0.55 : 0), radius: lifted ? 7 : 0, y: 3)
        .scaleEffect(reduceMotion ? 1 : active ? 1.075 : lifted ? 1.045 : 1,
                     anchor: item.id == scrollID || item.id == releases.first?.id ? .leading : item.id == releases.last?.id ? .trailing : .center)
        .animation(animation, value: lifted)
        .onHover { inside in
            if inside { hoveredID = item.id } else if hoveredID == item.id { hoveredID = nil }
        }
        .gesture(TapGesture(count: 2).onEnded { open(item) }
            .exclusively(before: TapGesture().onEnded { select(item) }))
        .help(item.title)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select(item) }
    }

    private func verticalTarget(_ step: Int) -> FeedSelection? {
        FeedSelection.adjacentRow(from: row, step: step, column: currentIndex - firstIndex, visible: visibleRows)
    }

    private func moveVertically(_ step: Int) {
        guard let next = verticalTarget(step) else { return }
        withAnimation(animation) {
            expanded.wrappedValue = nil
            selection = next
        }
    }

    private func verticalArrow(_ step: Int) -> some View {
        let label = step < 0 ? "Перейти на ряд выше" : "Перейти на ряд ниже"
        return Button { moveVertically(step) } label: {
            Image(systemName: step < 0 ? "arrow.up" : "arrow.down").font(.system(size: 18))
        }
        .buttonStyle(LibrixIconButtonStyle(size: 36))
        .disabled(verticalTarget(step) == nil)
        .focusable(false)
        .help(label)
        .accessibilityLabel(label)
    }

    private func arrow(_ step: Int) -> some View {
        Button { move(step) } label: {
            Image(systemName: step < 0 ? "arrow.left" : "arrow.right").font(.system(size: 22))
        }
        .buttonStyle(LibrixIconButtonStyle())
        .focusable(false)
        .disabled(!releases.indices.contains(currentIndex + step))
        .accessibilityLabel(step < 0 ? "Предыдущий тайтл" : "Следующий тайтл")
    }

    private func move(_ step: Int) {
        let next = currentIndex + step
        guard releases.indices.contains(next) else { return }
        select(releases[next], activate: false)
    }

    private func revealSelection() {
        guard let index = selectedIndex else { return }
        if index < firstIndex {
            scrollID = releases[index].id
        } else if index >= firstIndex + visibleCount {
            scrollID = releases[index - visibleCount + 1].id
        }
    }

    private func select(_ item: FeedTitle, activate: Bool = true) {
        keyboardFocus = true
        let target = FeedSelection(row: row, id: item.id)
        withAnimation(animation) {
            expanded.wrappedValue = activate && expanded.wrappedValue != target ? target : nil
            selection = target
            revealSelection()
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
    var inset: CGFloat = 36
    let open: (WatchHistoryTitle) -> Void
    @State private var hidden: WatchHistoryTitle?
    @State private var query = ""
    @State private var unfinished = false

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let titles = history.visibleTitles.filter {
            (!unfinished || !$0.latest.isCompleted($0.latest.episodeID)) &&
            (term.isEmpty || $0.records.contains { $0.title.localizedCaseInsensitiveContains(term) })
        }
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text("История просмотров").font(.system(size: 20, weight: .medium))
                Text(titles.count.formatted()).foregroundStyle(SmotriTheme.muted)
                Spacer()
                if AnimeGoAccount.shared.hasSession {
                    Text("AnimeGo · только «Продолжить просмотр»")
                        .font(.caption).foregroundStyle(SmotriTheme.muted)
                        .help("AnimeGo показывает последние серии без даты просмотра. Полная история недоступна.")
                }
                if history.syncing { ProgressView().controlSize(.small) }

            }
            HStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(SmotriTheme.muted)
                    TextField("Поиск по истории", text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12).frame(height: 36)
                .background(SmotriTheme.button, in: RoundedRectangle(cornerRadius: 8))
                Picker("Фильтр", selection: $unfinished) {
                    Text("Все").tag(false)
                    Text("В процессе").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if let error = openError ?? history.historyError {
                Text(error).font(.caption).foregroundStyle(SmotriTheme.muted)
            }
            if titles.isEmpty {
                ContentUnavailableView(term.isEmpty && !unfinished ? "История пуста" : "Нет совпадений",
                                       systemImage: "clock.arrow.circlepath",
                                       description: Text(term.isEmpty && !unfinished ? "Здесь появятся просмотренные тайтлы." : "Измените запрос или фильтр."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 18, alignment: .top)], spacing: 22) {
                        ForEach(titles) { item in
                            HistoryTile(item: item, open: { open(item) }, hide: {
                                history.hide(item)
                                hidden = item
                            })
                        }
                    }
                    .padding(.bottom, 60)
                }.scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, inset).padding(.top, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SmotriTheme.background)
        .overlay(alignment: .bottom) {
            if let hidden {
                HStack(spacing: 16) {
                    Text("«" + hidden.latest.title + "» скрыто из истории").lineLimit(1)
                    Button("Отменить") { history.restore(hidden); self.hidden = nil }
                        .keyboardShortcut("z", modifiers: .command)
                }
                .padding(14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(20)
                .task(id: hidden.id) {
                    try? await Task.sleep(for: .seconds(7))
                    if !Task.isCancelled { self.hidden = nil }
                }
            }
        }
    }
}

private struct HistoryTile: View {
    let item: WatchHistoryTitle
    let open: () -> Void
    let hide: () -> Void
    @State private var hovered = false

    @ViewBuilder private var actions: some View {
        Button(action: open) { Label("Смотреть", systemImage: "play") }
        Divider()
        Button(action: hide) { Label("Скрыть из истории", systemImage: "eye.slash") }
    }

    var body: some View {
        Button(action: open) { HistoryCard(title: item) }
            .buttonStyle(.plain)
            .overlay(alignment: .topTrailing) {
                Menu { actions } label: {
                    Image(systemName: "ellipsis").font(.headline).frame(width: 30, height: 30)
                        .background(.black.opacity(0.75), in: Circle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Действия с тайтлом «" + item.latest.title + "»")
                .padding(7).opacity(hovered ? 1 : 0)
            }
            .onHover { hovered = $0 }
            .contextMenu { actions }
            .accessibilityAction(named: "Скрыть из истории", hide)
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
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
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
            Text(episodeDisplayTitle(item.episodeNumber) + " · " + (item.source ?? (item.releaseID > 0 ? "AniLiberty" : "AnimeGo")))
                .font(.caption).foregroundStyle(SmotriTheme.muted).lineLimit(1)
            ProgressView(value: item.position(for: item.episodeID)?.fraction ?? 0)
                .tint(SmotriTheme.accent).controlSize(.small)
        }
    }
}

struct BookmarkTabs: View {
    let items: [BookmarkTitle]
    @Binding var filter: BookmarkFilter

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tabs(compact: false).fixedSize(horizontal: true, vertical: false)
            tabs(compact: true).fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) {
                HStack { tab(.all); tab(.category(.favorites)) }
                ScrollView(.horizontal) { collections(compact: true) }
                    .scrollIndicators(.hidden)
                    .frame(height: 36)
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 9))
    }

    private func tabs(compact: Bool) -> some View {
        HStack(spacing: 3) {
            tab(.all, compact: compact)
            tab(.category(.favorites), compact: compact)
            Divider().frame(height: 22).padding(.horizontal, 4)
            collections(compact: compact)
        }
    }

    private func collections(compact: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(BookmarkCategory.collections) { category in
                tab(.category(category), compact: compact)
            }
        }
    }

    private func tab(_ item: BookmarkFilter, compact: Bool = false) -> some View {
        let selected = item == filter
        let count = items.count(where: item.contains)
        return Button {
            filter = item
        } label: {
            HStack(spacing: compact ? 5 : 8) {
                Text(item.title).font(.system(size: compact ? 12 : 14, weight: .semibold))
                Text(String(count))
                    .font(.system(size: compact ? 11 : 12, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22)
                    .background(Color.white.opacity(selected ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 5))
            }
            .foregroundStyle(selected ? .white : Color(white: 0.74))
            .padding(.horizontal, compact ? 8 : 13)
            .frame(height: compact ? 35 : 40)
            .background(selected ? Color(red: 0.86, green: 0.18, blue: 0.18) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityValue(String(count))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct BookmarksPage: View {
    let account: AniLibertyAccount
    let viewport: CGSize
    let openError: String?
    let open: (BookmarkTitle) -> Void
    @State private var store = BookmarkStore.shared
    private struct Export {
        let service: PlaybackProviderID
        let collections: Bool
        let count: Int
    }
    @State private var exportTo: Export?
    @Environment(\.scenePhase) private var bookmarkPhase
    @State private var filter = BookmarkFilter.all
    @State private var query = ""
    @State private var showSettings = false
    @State private var sortByTitle = false
    @State private var hideWatched = false
    @State private var refreshing = false
    @State private var alerts = EpisodeAlerts.shared

    private var filteredItems: [BookmarkTitle] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.items.filter {
            (!hideWatched || $0.collection != .watched) &&
            (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term))
        }
    }

    private var entries: [BookmarkTitle] {
        let filtered = filteredItems.filter(filter.contains)
        return sortByTitle ? filtered.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        } : filtered
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 165, maximum: 232), spacing: 10, alignment: .top)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Избранное и коллекции").font(.system(size: 20, weight: .medium))
                Text("Звёздочку и коллекцию можно менять независимо.").font(.system(size: 14))
                    .foregroundStyle(SmotriTheme.muted)
            }
            .padding(.vertical, 16)

            HStack(spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Поиск по избранному", text: $query)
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
                .popover(isPresented: $showSettings) {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Показывать просмотренные релизы", isOn: Binding(
                            get: { !hideWatched }, set: { hideWatched = !$0 }
                        ))
                        Toggle("Сортировать по названию", isOn: $sortByTitle)
                        ForEach([PlaybackProviderID.aniLiberty, .yummy], id: \.self) { service in
                            ForEach([false, true], id: \.self) { collections in
                                let count = store.exportCount(service, collections: collections)
                                if count > 0 {
                                    let kind = collections ? "Коллекции" : "Любимые"
                                    Button("\(kind) → \(service.rawValue) (\(count))") {
                                        showSettings = false
                                        exportTo = Export(service: service, collections: collections, count: count)
                                    }
                                }
                            }
                        }
                    }
                    .toggleStyle(.switch)
                    .padding(16)
                    .frame(width: 350, alignment: .leading)
                    .background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 4))
                }
            }

            BookmarkTabs(items: filteredItems, filter: $filter)
                .onChange(of: filter) { _, value in
                    if value == .category(.watched) { hideWatched = false }
                }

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
                                BookmarkActions(title: item, store: store)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
                .id(filter)
            }
        }
        .padding(.horizontal, SmotriTheme.sideInset(viewport.width))
        .padding(.bottom, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SmotriTheme.background)
        .task(id: bookmarkPhase) {
            guard bookmarkPhase == .active else { return }
            while !Task.isCancelled {
                await store.refresh()
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
            }
        }
        .confirmationDialog("Отправить в \(exportTo?.service.rawValue ?? "")?", isPresented: Binding(
            get: { exportTo != nil }, set: { if !$0 { exportTo = nil } }
        ), presenting: exportTo) { request in
            Button("Отправить") { Task { await store.export(request.service, collections: request.collections) } }
            Button("Отмена", role: .cancel) {}
        } message: { request in
            Text(request.collections
                ? "Локальных записей в коллекциях: \(request.count). Уже назначенные на сервисе коллекции сохранятся."
                : "Будут добавлены локальные звёзды (\(request.count)). Коллекции не изменятся.")
        }
    }

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await store.refresh()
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
        let preferred = item.libertyPoster.flatMap(URL.init(string:)) ?? (item.source == "AniLiberty" ? url : nil)
        return PosterReference(url: url, aniLibertyURL: preferred, title: item.title, shikimoriID: shikimoriID)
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
                        Text(item.collection?.label ?? item.category.label).font(.caption)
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
            .accessibilityValue(item.collection?.label ?? item.category.label)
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
        .task(id: account.sessionID) {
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


private struct FeaturedInformation: View {
    let item: FeedTitle
    @State private var resolved: SearchSuggestion?
    @State private var summary: String?
    @State private var latest: EpisodeAlerts.Snapshot?
    @State private var fetching = false

    var body: some View {
        let source = resolved ?? item.source
        let details = source?.metadata
        let genres = source?.genres.isEmpty == false ? source?.genres : item.history?.latest.genreNames
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title).font(.system(size: 32, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
            if let original = details?.originalTitle, !original.isEmpty {
                Text(original).font(.system(size: 16)).lineLimit(1)
            }
            if let genres, !genres.isEmpty {
                Text(genres.joined(separator: " | ")).font(.system(size: 14)).lineLimit(1)
            }
            HStack(spacing: 10) {
                if let source { BookmarkMenu(title: source.bookmark) }
                if item.isAnnouncement {
                    Text(item.source.flatMap { AnnouncementIndex.shared.date(for: $0) }.map { "Премьера · " + $0 } ?? "Анонс")
                        .foregroundStyle(SmotriTheme.muted)
                } else if let episode = item.episode ?? latest?.latest, episode > 0 {
                    Text(episodeDisplayTitle(episode)).font(.system(size: 14, weight: .black))
                        .padding(.horizontal, 12).frame(height: 36)
                        .background(SmotriTheme.accent, in: RoundedRectangle(cornerRadius: 4))
                }
                if let latest, let number = item.episode, latest.latest > number {
                    Text("Доступна серия " + latest.latest.formatted() + " · " + (latest.service ?? ""))
                        .fontWeight(.medium).lineLimit(1)
                }
                if let details {
                    Text(details.provider.rawValue).foregroundStyle(SmotriTheme.muted)
                    if let year = details.year { Text(String(year)).foregroundStyle(SmotriTheme.muted) }
                }
                if let progress = item.history?.latest, progress.duration > 0 {
                    ProgressView(value: min(1, max(0, progress.position / progress.duration)))
                        .frame(width: 108).controlSize(.small)
                }
                if fetching { ProgressView().controlSize(.small) }
            }.padding(.vertical, 7)
            if let description = summary ?? details?.description, !description.isEmpty {
                Text(description).font(.system(size: 16)).foregroundStyle(SmotriTheme.muted)
                    .lineSpacing(5).lineLimit(3).frame(maxHeight: 75, alignment: .topLeading)
            }
        }
        .task {
            if case .liberty = item.source, (item.episode ?? 0) > 1 { return }
            fetching = true
            defer { fetching = false }
            do {
                try await Task.sleep(for: .milliseconds(260))
                if let history = item.history {
                    for record in history.records {
                        try Task.checkCancellation()
                        if let value = try? await record.resolvedSource() { resolved = value; break }
                    }
                }
                try Task.checkCancellation()
                guard let selection = resolved ?? item.source else { return }
                let value = await selection.enrichedSource()
                resolved = value
                switch value {
                case .animeGo(let go):
                    summary = try? await AnimeGoSearch.description(for: go)
                case .yummy(let yummy):
                    if let full = try? await YummyAnime.shared.detail(for: yummy) { resolved = .yummy(full) }
                case .liberty: break
                }
                try Task.checkCancellation()
                if value.playbackSource.announced { AnnouncementIndex.shared.record(value); return }
                if item.history != nil || item.episode == nil || item.episode == 1 {
                    let episodes = try await CatalogPlaybackProvider().episodes(for: value.playbackSource)
                    if episodes.isNominalPremiere { AnnouncementIndex.shared.record(value) }
                    latest = EpisodeAlerts.latestAvailable(in: episodes)
                }
            } catch { /* The saved title remains playable without optional metadata. */ }
        }
    }
}
