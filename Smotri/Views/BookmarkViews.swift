import Foundation
import SwiftUI
import Observation



struct BookmarkMenu: View {
    let title: BookmarkTitle
    @State private var store = BookmarkStore.shared

    var body: some View {
        Menu {
            ForEach(BookmarkCategory.allCases) { category in
                Button {
                    store.set(title, category: category)
                } label: {
                    if store.category(for: title.id) == category {
                        Label(category.rawValue, systemImage: "checkmark")
                    } else {
                        Text(category.rawValue)
                    }
                }
            }
            if store.category(for: title.id) != nil {
                Divider()
                Button("Убрать из списка") { store.set(title, category: nil) }
            }
        } label: {
            Image(systemName: store.category(for: title.id) == nil ? "star" : "star.fill")
                .font(.system(size: 18))
                .frame(width: 48, height: 36)
                .background(store.category(for: title.id) == nil ? SmotriTheme.button : SmotriTheme.accent,
                            in: RoundedRectangle(cornerRadius: 4))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Избранное")
        .help(store.category(for: title.id)?.rawValue ?? "Добавить в список")
    }
}

struct UniversalTitleHeader: View {
    let content: TitlePresentation
    var bookmark: BookmarkTitle? = nil
    var releaseStatus: ReleaseStatus? = nil
    var schedule: ReleaseSchedule? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 32) {
                CachedPoster(poster: content.poster) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(SmotriTheme.surface)
                }
                .frame(width: SmotriTheme.releaseAvatar, height: SmotriTheme.releaseAvatar)
                .clipped()
                .clipShape(Circle())
                VStack(alignment: .leading, spacing: 12) {
                    Text(content.title).font(.system(size: 34, weight: .black))
                    if let subtitle = content.subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 4) {
                        if let bookmark { BookmarkMenu(title: bookmark) }
                        if let year = content.year {
                            Text(String(year)).font(.system(size: 14)).padding(.horizontal, 12).frame(height: 36)
                                .background(Color(white: 0.26), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    if let releaseStatus {
                        Text(releaseStatus.label).font(.subheadline.weight(.semibold))
                        if releaseStatus == .ongoing || releaseStatus == .anons {
                            if let number = schedule?.nextEpisodeNumber(),
                               let upcoming = schedule?.upcoming(Double(number)), upcoming.date != nil {
                                Text("Серия \(number) · \(upcoming.label)")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            } else if releaseStatus == .ongoing {
                                Text("Дата следующей серии неизвестна")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            if let description = content.description, !description.isEmpty {
                Text(description).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}


struct CatalogTitleRow: View {
    let title: String
    let subtitle: String?
    let year: Int?
    let poster: PosterReference
    let description: String?
    let sources: String
    var genres: [String] = []
    var type: String? = nil
    var bookmark: BookmarkTitle? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            CachedPoster(poster: poster) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(.white.opacity(0.08))
                    .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
            }
            .frame(width: 160, height: 240)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 20, weight: .medium)).lineLimit(2).padding(.top, 16)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                if !genres.isEmpty {
                    Text(genres.joined(separator: " | ")).font(.system(size: 14)).foregroundStyle(SmotriTheme.muted)
                }
                HStack(spacing: 4) {
                    if let bookmark { BookmarkMenu(title: bookmark) }
                    if let year {
                        Text(String(year))
                            .font(.system(size: 14)).padding(.horizontal, 12).frame(height: 36)
                            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 4))
                    }
                    if let type {
                        Text(type).font(.system(size: 14)).padding(.horizontal, 12).frame(height: 36)
                            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                if let description, !description.isEmpty {
                    Text(description).font(.system(size: 14)).foregroundStyle(SmotriTheme.muted).lineSpacing(4).lineLimit(4).frame(maxHeight: 85, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
