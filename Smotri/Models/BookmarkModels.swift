import Foundation

enum BookmarkCategory: String, Codable, CaseIterable, Identifiable {
    case favorites = "Любимые"
    case watching = "Смотрю"
    case planned = "В планах"
    case watched = "Просмотрено"
    case paused = "Отложено"
    case dropped = "Брошено"
    var id: String { rawValue }
}

struct BookmarkTitle: Codable, Identifiable {
    let id: String
    let source: String
    let sourceID: String
    let title: String
    let poster: String?
    var category: BookmarkCategory
    var yummyID: Int? = nil
}
