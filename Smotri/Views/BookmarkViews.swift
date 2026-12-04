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
            Label(store.category(for: title.id)?.rawValue ?? "В избранное", systemImage: "bookmark")
        }
        .help("Личный список в приложении")
    }
}

struct UniversalTitleHeader: View {
    let content: TitlePresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 26) {
                AsyncImage(url: content.posterURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(SmotriTheme.surface)
                }
                .frame(width: 160, height: 240)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 12) {
                    Text(content.title).font(.largeTitle.weight(.black))
                    if let subtitle = content.subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let year = content.year {
                        Text(String(year))
                            .font(.subheadline)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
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
    let posterURL: URL?
    let description: String?
    let sources: String

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            AsyncImage(url: posterURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(.white.opacity(0.08))
                    .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
            }
            .frame(width: 160, height: 240)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title2.bold()).lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    if let year {
                        Text(String(year))
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    }
                    Text(sources).font(.caption).foregroundStyle(.secondary)
                }
                if let description, !description.isEmpty {
                    Text(description).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(SmotriTheme.surface.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }
}
