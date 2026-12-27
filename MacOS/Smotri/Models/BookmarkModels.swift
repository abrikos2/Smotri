import Foundation

enum BookmarkCategory: String, Codable, CaseIterable, Identifiable {
    case favorites = "Любимые"
    case watching = "Смотрю"
    case planned = "В планах"
    case watched = "Просмотрено"
    case paused = "Отложено"
    case dropped = "Брошено"
    var id: String { rawValue }

    // Raw values are persisted by previous versions. Keep display names independent.
    static let collections: [Self] = [.planned, .watching, .watched, .paused, .dropped]
    var label: String { self == .planned ? "Запланировано" : rawValue }
    var libertyType: String? {
        switch self {
        case .planned: "PLANNED"
        case .watching: "WATCHING"
        case .watched: "WATCHED"
        case .paused: "POSTPONED"
        case .dropped: "ABANDONED"
        case .favorites: nil
        }
    }
}

/// A view filter, deliberately not a persisted or remote list category.
enum BookmarkFilter: Hashable {
    case all
    case category(BookmarkCategory)

    static var options: [Self] { [.all, .category(.favorites)] + BookmarkCategory.collections.map(Self.category) }

    var title: String {
        switch self {
        case .all: "Все"
        case .category(let category): category.label
        }
    }

    func contains(_ title: BookmarkTitle) -> Bool {
        switch self {
        case .all: true
        case .category(.favorites): title.starred
        case .category(let category): title.collection == category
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
    var libertyID: Int? = nil
    var watchStatus: BookmarkCategory? = nil
    var libertyPoster: String? = nil
    var starred: Bool { category == .favorites }
    var collection: BookmarkCategory? { starred ? watchStatus : category }

    func marked(star: Bool, status: BookmarkCategory?) -> Self? {
        guard star || status != nil else { return nil }
        var copy = self
        copy.category = star ? .favorites : (status ?? .favorites)
        copy.watchStatus = star ? status : nil
        return copy
    }

    mutating func merge(_ other: BookmarkTitle) {
        link(other)
        let status = collection ?? other.collection
        if let combined = marked(star: starred || other.starred, status: status) { self = combined }
    }

    func remoteID(_ provider: PlaybackProviderID) -> Int? {
        switch provider {
        case .aniLiberty: libertyID ?? (source == provider.rawValue ? Int(sourceID) : nil)
        case .yummy: yummyID ?? (source == provider.rawValue ? Int(sourceID) : nil)
        default: nil
        }
    }

    func matches(_ other: BookmarkTitle) -> Bool {
        if id == other.id || (source == other.source && sourceID == other.sourceID) { return true }
        return [PlaybackProviderID.aniLiberty, .yummy].contains {
            guard let value = remoteID($0) else { return false }
            return value == other.remoteID($0)
        }
    }

    mutating func link(_ other: BookmarkTitle) {
        libertyID = libertyID ?? other.remoteID(.aniLiberty)
        if let preferred = other.libertyPoster ?? (other.source == "AniLiberty" ? other.poster : nil) {
            libertyPoster = preferred
        }
        yummyID = yummyID ?? other.remoteID(.yummy)
    }
}
