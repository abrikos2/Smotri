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

/// A view filter, deliberately not a persisted or remote list category.
enum BookmarkFilter: Hashable {
    case all
    case category(BookmarkCategory)

    static var options: [Self] { [.all] + BookmarkCategory.allCases.map(Self.category) }

    var title: String {
        switch self {
        case .all: "Все"
        case .category(let category): category.rawValue
        }
    }

    func includes(_ category: BookmarkCategory) -> Bool {
        self == .all || self == .category(category)
    }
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
