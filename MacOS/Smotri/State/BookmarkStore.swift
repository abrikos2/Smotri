import Foundation
import Observation

private struct BookmarkChange: Codable, Equatable {
    let titleID: Int
    let star: Bool
    let category: BookmarkCategory?
    var sent: Bool? = nil

    func confirmed(in rows: [BookmarkTitle], provider: PlaybackProviderID) -> Bool {
        let matching = rows.filter { $0.remoteID(provider) == titleID }
        if star { return matching.contains(where: { $0.starred }) == (category != nil) }
        return matching.compactMap(\.collection).first == category
    }
}

private struct BookmarkMirror: Codable {
    let session: String
    var rows: [BookmarkTitle] = []
    var pending: [BookmarkChange] = []
    var confirmed: Set<Int>? = nil
    var confirmedCollections: Set<Int>? = nil

    mutating func replace(_ values: [BookmarkTitle], provider: PlaybackProviderID) {
        rows = values
        let ids = values.filter { $0.category == .favorites }.compactMap { $0.remoteID(provider) }
        confirmed = (confirmed ?? []).union(ids)
        let grouped = values.filter { $0.collection != nil }.compactMap { $0.remoteID(provider) }
        confirmedCollections = (confirmedCollections ?? []).union(grouped)
    }

    mutating func enqueue(_ change: BookmarkChange) {
        pending.removeAll { $0.titleID == change.titleID && $0.star == change.star }
        pending.append(change)
    }
}

@MainActor @Observable
final class BookmarkStore {
    static let shared = BookmarkStore(defaults: .standard, accounts: .init(liberty: .shared, yummy: .shared, anime: .shared))
    private let storageKey = "bookmarks.categories.v1"
    private let mirrorKey = "bookmarks.remote.v1"
    private let defaults: UserDefaults
    private let accounts: HistoryAccounts
    private let providers: [PlaybackProviderID] = [.aniLiberty, .yummy]
    private var local: [BookmarkTitle] = []
    private var mirrors: [PlaybackProviderID: BookmarkMirror] = [:]
    private var errors: [PlaybackProviderID: String] = [:]
    private var workers: [PlaybackProviderID: Task<Void, Never>] = [:]
    private var revisions: [PlaybackProviderID: Int] = [:]
    private(set) var items: [BookmarkTitle] = []
    var syncError: String? { errors.isEmpty ? nil : errors.values.sorted().joined(separator: "\n") }

    init(defaults: UserDefaults, accounts: HistoryAccounts) {
        self.defaults = defaults
        self.accounts = accounts
        if let data = defaults.data(forKey: storageKey) {
            local = (try? JSONDecoder().decode([BookmarkTitle].self, from: data)) ?? []
        }
        if let data = defaults.data(forKey: mirrorKey) {
            mirrors = (try? JSONDecoder().decode([PlaybackProviderID: BookmarkMirror].self, from: data)) ?? [:]
        }
        reconcile()
        rebuild()
    }

    private func reconcile() {
        for provider in providers where mirrors[provider]?.session != accounts.session(provider) {
            workers[provider]?.cancel()
            workers[provider] = nil
            revisions[provider, default: 0] += 1
            errors[provider] = nil
            mirrors[provider] = accounts.session(provider).map { BookmarkMirror(session: $0) }
        }
    }

    func category(for title: BookmarkTitle) -> BookmarkCategory? {
        items.first(where: { $0.matches(title) })?.category
    }

    func entry(for title: BookmarkTitle) -> BookmarkTitle? {
        items.first { $0.matches(title) }
    }

    func set(_ title: BookmarkTitle, category: BookmarkCategory?) {
        let star = category == .favorites || (category == nil && entry(for: title)?.starred == true)
        update(title, star: star, target: category)
    }

    func setCollection(_ title: BookmarkTitle, to category: BookmarkCategory?) {
        guard category != .favorites else { return }
        update(title, star: false, target: category)
    }

    private func update(_ title: BookmarkTitle, star: Bool, target: BookmarkCategory?) {
        reconcile()
        var updated = title
        let previous = entry(for: title)
        if let previous { updated.link(previous) }
        let value = updated.marked(star: star ? target != nil : previous?.starred == true,
                                   status: star ? previous?.collection : target)
        local.removeAll { $0.matches(updated) }
        if let value { local.insert(value, at: 0) }
        var affected: [PlaybackProviderID] = []
        for provider in providers {
            guard var mirror = mirrors[provider], let id = updated.remoteID(provider), id > 0 else { continue }
            mirror.enqueue(.init(titleID: id, star: star, category: target))
            mirror.rows = mirror.rows.compactMap { row in
                guard row.matches(updated) else { return row }
                return row.marked(star: !star && row.starred, status: star ? row.collection : nil)
            }
            mirrors[provider] = mirror
            revisions[provider, default: 0] += 1
            affected.append(provider)
        }
        persist()
        for provider in affected { _ = schedule(provider) }
    }

    func exportCount(_ provider: PlaybackProviderID, collections: Bool = false) -> Int {
        exportChanges(provider, collections: collections).count
    }

    private func exportChanges(_ provider: PlaybackProviderID, collections: Bool) -> [BookmarkChange] {
        guard let mirror = mirrors[provider], mirror.session == accounts.session(provider) else { return [] }
        var taken = Set(mirror.rows.filter { collections ? $0.collection != nil : $0.starred }
            .compactMap { $0.remoteID(provider) })
        taken.formUnion(mirror.pending.filter { $0.star != collections }.map(\.titleID))
        return local.compactMap { item in
            guard let id = item.remoteID(provider), id > 0, let current = entry(for: item) else { return nil }
            let category = collections ? item.collection : (item.starred ? BookmarkCategory.favorites : nil)
            guard let category, BookmarkFilter.category(category).contains(current), taken.insert(id).inserted else { return nil }
            return BookmarkChange(titleID: id, star: !collections, category: category)
        }
    }

    func export(_ provider: PlaybackProviderID, collections: Bool = false) async {
        reconcile()
        guard let session = mirrors[provider]?.session else { return }
        let requested = exportChanges(provider, collections: collections)
        guard !requested.isEmpty else { return }
        await schedule(provider)?.value
        guard accounts.session(provider) == session, errors[provider] == nil else { return }
        let changes = exportChanges(provider, collections: collections).filter { requested.contains($0) }
        guard !changes.isEmpty else { return }
        for change in changes { mirrors[provider]?.enqueue(change) }
        revisions[provider, default: 0] += 1
        persist()
        await schedule(provider)?.value
    }

    func refresh() async {
        reconcile()
        persist()
        let tasks = providers.compactMap { schedule($0) }
        for task in tasks { await task.value }
    }

    // One writer per account. A late read cannot undo a new edit or repopulate a signed-out profile.
    private func schedule(_ provider: PlaybackProviderID) -> Task<Void, Never>? {
        guard let session = mirrors[provider]?.session else { return nil }
        if let running = workers[provider] { return running }
        let task = Task { [self] in
            defer { if mirrors[provider]?.session == session { workers[provider] = nil } }
            while !Task.isCancelled && accounts.session(provider) == session {
                let revision = revisions[provider]
                do {
                    while let change = mirrors[provider]?.pending.first(where: { $0.sent != true }) {
                        try Task.checkCancellation()
                        guard accounts.session(provider) == session else { return }
                        try await send(change, provider: provider)
                        guard accounts.session(provider) == session else { return }
                        if let index = mirrors[provider]?.pending.firstIndex(of: change) {
                            // Persist the acknowledgement. Recheck reads without replaying writes.
                            mirrors[provider]?.pending[index].sent = true
                            persist()
                        }
                    }
                    guard accounts.session(provider) == session else { return }
                    let changes = mirrors[provider]?.pending ?? []
                    var fresh = try await fetch(provider, session: session)
                    for seconds in [1, 2, 4] {
                        guard revisions[provider] == revision,
                              changes.contains(where: { !$0.confirmed(in: fresh, provider: provider) }) else { break }
                        try await Task.sleep(for: .seconds(seconds))
                        guard accounts.session(provider) == session else { return }
                        if revisions[provider] != revision { break }
                        fresh = try await fetch(provider, session: session)
                    }
                    guard accounts.session(provider) == session else { return }
                    if revisions[provider] != revision { continue }
                    guard changes.allSatisfy({ $0.confirmed(in: fresh, provider: provider) }) else {
                        errors[provider] = "\(provider.rawValue) · Изменения ещё не подтверждены. Обновите список."
                        return
                    }
                    mirrors[provider]?.pending.removeAll()
                    mirrors[provider]?.replace(fresh, provider: provider)
                    errors[provider] = nil
                    persist()
                    return
                } catch {
                    guard !Task.isCancelled, accounts.session(provider) == session else { return }
                    if revisions[provider] != revision { continue }
                    errors[provider] = "\(provider.rawValue) · Не удалось обновить избранное. Повторите обновление."
                    return
                }
            }
        }
        workers[provider] = task
        return task
    }

    private func send(_ change: BookmarkChange, provider: PlaybackProviderID) async throws {
        if provider == .aniLiberty {
            if change.star {
                try await accounts.liberty.setFavorite(releaseID: change.titleID, added: change.category != nil)
            } else {
                try await accounts.liberty.setCollection(releaseID: change.titleID, category: change.category)
            }
        } else if change.star {
            try await accounts.yummy.setFavorite(animeID: change.titleID, added: change.category != nil)
        } else {
            try await accounts.yummy.setList(animeID: change.titleID, category: change.category)
        }
    }

    private func fetch(_ provider: PlaybackProviderID, session: String) async throws -> [BookmarkTitle] {
        if provider == .yummy {
            return try await accounts.yummy.listItems().compactMap { item in
                guard let category = item.category else { return nil }
                let id = item.remoteIDs?.shikimoriID.map { "shiki:\($0)" } ?? "yummy:\(item.id)"
                let art = item.poster?.medium ?? item.poster?.fullsize
                return BookmarkTitle(id: id, source: "YummyAnime", sourceID: String(item.id), title: item.title,
                                     poster: art.map { $0.hasPrefix("//") ? "https:" + $0 : $0 },
                                     category: category, yummyID: item.id, watchStatus: item.watchStatus)
            }
        }
        let index = try await accounts.liberty.collectionIndex()
        var result: [BookmarkTitle] = []
        let categories = [BookmarkCategory.favorites] + BookmarkCategory.collections.filter { index.values.contains($0) }
        for category in categories {
            var page = 1
            repeat {
                try Task.checkCancellation()
                guard accounts.session(provider) == session else { throw CancellationError() }
                let batch: FavoritesPage
                if category == .favorites { batch = try await accounts.liberty.favorites(page: page) }
                else { batch = try await accounts.liberty.collectionReleases(category, page: page) }
                guard batch.meta.pagination.currentPage == page else { throw URLError(.badServerResponse) }
                for release in batch.data where category == .favorites || index[release.id] == category {
                    let id = release.shikimori?.id.map { "shiki:\($0)" } ?? "liberty:\(release.id)"
                    result.append(BookmarkTitle(id: id, source: "AniLiberty", sourceID: String(release.id),
                                                title: release.name.main, poster: release.posterURL?.absoluteString,
                                                category: category, libertyID: release.id))
                }
                if page >= batch.meta.pagination.totalPages { break }
                page += 1
            } while true
        }
        return result
    }

    private func rebuild() {
        var merged = [BookmarkTitle]()
        var positions: [String: Int] = [:]
        let live = providers.flatMap { mirrors[$0]?.rows ?? [] }
        // A confirmed membership follows the service on subsequent refreshes. An unsent edit
        // or a local-only title remains available, even when the network is down.
        let visible = local.compactMap { item -> BookmarkTitle? in
            var starManaged = false, collectionManaged = false
            var starPending = false, collectionPending = false
            for provider in providers {
                guard let id = item.remoteID(provider), let mirror = mirrors[provider] else { continue }
                if mirror.confirmed?.contains(id) == true { starManaged = true }
                if mirror.confirmedCollections?.contains(id) == true { collectionManaged = true }
                for edit in mirror.pending where edit.titleID == id {
                    if edit.star { starPending = true } else { collectionPending = true }
                }
            }
            return item.marked(star: item.starred && (!starManaged || starPending),
                               status: collectionManaged && !collectionPending ? nil : item.collection)
        }
        for item in visible + live {
            var keys = [item.id, item.source + ":" + item.sourceID]
            for provider in providers {
                if let id = item.remoteID(provider) { keys.append(provider.rawValue + ":" + String(id)) }
            }
            let index = keys.compactMap { positions[$0] }.first ?? merged.count
            if index == merged.count { merged.append(item) }
            else { merged[index].merge(item) }
            for key in keys { positions[key] = index }
        }
        items = merged
    }

    private func persist() {
        rebuild()
        defaults.set(try? JSONEncoder().encode(local), forKey: storageKey)
        defaults.set(try? JSONEncoder().encode(mirrors), forKey: mirrorKey)
    }
}
