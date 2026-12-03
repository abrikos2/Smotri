import Foundation
import Observation

@MainActor
@Observable
final class BookmarkStore {
    static let shared = BookmarkStore()
    private let storageKey = "bookmarks.categories.v1"
    private(set) var items: [BookmarkTitle] = []
    private(set) var syncError: String?
    private var uploadTasks: [Int: Task<Void, Never>] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode([BookmarkTitle].self, from: data) {
            items = saved
        }
    }

    func category(for id: String) -> BookmarkCategory? {
        items.first { $0.id == id }?.category
    }

    func set(_ title: BookmarkTitle, category: BookmarkCategory?) {
        let yummyID = title.yummyID ?? items.first(where: { $0.id == title.id })?.yummyID
        items.removeAll { $0.id == title.id }
        if let category {
            var updated = title
            updated.category = category
            updated.yummyID = yummyID
            items.insert(updated, at: 0)
        }
        persist()
        guard category != .favorites, let yummyID, YummyAnime.shared.isSignedIn else { return }
        let previous = uploadTasks[yummyID]
        uploadTasks[yummyID] = Task {
            await previous?.value
            do {
                try await YummyAnime.shared.setList(animeID: yummyID, category: category)
                syncError = nil
            } catch {
                syncError = "Не удалось обновить список YummyAnime: \(error.localizedDescription)"
            }
        }
    }

    func importYummyLists() async {
        guard YummyAnime.shared.isSignedIn else { return }
        do {
            for task in uploadTasks.values { await task.value }
            guard syncError == nil else { return }
            let remote = try await YummyAnime.shared.listItems()
            for item in remote {
                let category = item.category ?? .favorites
                let id = item.remoteIDs?.shikimoriID.map { "shiki:\($0)" } ?? "yummy:\(item.id)"
                if let index = items.firstIndex(where: { $0.id == id }) {
                    items[index].yummyID = item.id
                    items[index].category = category
                } else {
                    items.append(BookmarkTitle(id: id, source: "YummyAnime", sourceID: String(item.id),
                                               title: item.title,
                                               poster: item.poster?.medium ?? item.poster?.fullsize,
                                               category: category, yummyID: item.id))
                }
            }
            persist()
            syncError = nil
        } catch {
            syncError = "Не удалось загрузить списки YummyAnime: \(error.localizedDescription)"
        }
    }

    func importAniLibertyFavorites(account: AniLibertyAccount) async {
        guard account.token != nil else { return }
        do {
            var page = 1
            repeat {
                let result: FavoritesPage = try await account.favorites(page: page)
                for release in result.data {
                    let id = release.shikimori?.id.map { "shiki:\($0)" } ?? "liberty:\(release.id)"
                    guard !items.contains(where: { $0.id == id || ($0.source == "AniLiberty" && $0.sourceID == String(release.id)) }) else { continue }
                    items.append(BookmarkTitle(id: id, source: "AniLiberty", sourceID: String(release.id),
                                               title: release.name.main, poster: release.posterURL?.absoluteString,
                                               category: .favorites))
                }
                if result.meta.pagination.currentPage >= result.meta.pagination.totalPages { break }
                page += 1
            } while !Task.isCancelled
            persist()
        } catch {
            syncError = "Не удалось загрузить избранное AniLiberty: \(error.localizedDescription)"
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
