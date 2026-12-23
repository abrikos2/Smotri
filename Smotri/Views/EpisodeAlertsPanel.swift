import SwiftUI

struct EpisodeAlertsPanel: View {
    let alerts: EpisodeAlerts
    let open: (BookmarkTitle) -> Void
    let settings: () -> Void
    let browse: () -> Void
    @State private var hovered: String?

    var body: some View {
        let bookmarks = BookmarkStore.shared.items
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text("Новые серии").font(.system(size: 20, weight: .medium))
                if !alerts.unread.isEmpty {
                    Text(alerts.unread.count.formatted()).font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 7).frame(height: 21).background(SmotriTheme.accent, in: Capsule())
                }
                Spacer()
                Button(action: settings) { Image(systemName: "gearshape").font(.system(size: 17)) }
                    .buttonStyle(LibrixIconButtonStyle(size: 30))
                    .accessibilityLabel("Настройки уведомлений").help("Настройки уведомлений")
            }
            if alerts.unread.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bell").font(.system(size: 24)).foregroundStyle(SmotriTheme.muted)
                        .padding(.bottom, 4)
                    Text(bookmarks.isEmpty ? "В избранном пока пусто" : "Новых серий пока нет")
                        .font(.system(size: 15, weight: .medium))
                    Text(bookmarks.isEmpty ? "Добавьте тайтл в избранное, чтобы следить за выходом серий." :
                            "Здесь появятся обновления тайтлов из избранного.")
                        .font(.system(size: 13)).foregroundStyle(SmotriTheme.muted)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                .padding(22).frame(maxWidth: .infinity)
                .background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 8))
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(alerts.unread) { alert in
                            if let item = bookmarks.first(where: { $0.id == alert.id }) {
                                Button { open(item) } label: {
                                    HStack(spacing: 12) {
                                        CachedPoster(poster: PosterReference(url: item.poster.flatMap(URL.init(string:)))) { image in
                                            image.resizable().scaledToFill()
                                        } placeholder: { SmotriTheme.button }
                                        .frame(width: 40, height: 58).clipShape(RoundedRectangle(cornerRadius: 4))
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(alert.title).font(.system(size: 15, weight: .medium)).lineLimit(1)
                                            Text([episodeDisplayTitle(alert.episode), alert.service].compactMap { $0 }.joined(separator: " · "))
                                                .font(.system(size: 12)).foregroundStyle(SmotriTheme.muted).lineLimit(2)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(SmotriTheme.muted)
                                    }.padding(9).background(hovered == alert.id ? SmotriTheme.button : SmotriTheme.surface,
                                                           in: RoundedRectangle(cornerRadius: 6))
                                }.buttonStyle(.plain)
                                    .onHover { inside in hovered = inside ? alert.id : nil }
                            }
                        }
                    }
                }.frame(height: min(278, CGFloat(alerts.unread.count) * 82))
            }
            if alerts.failedChecks > 0 && !alerts.checking {
                Text("Не удалось проверить тайтлов — \(alerts.failedChecks)").font(.caption).foregroundStyle(SmotriTheme.muted)
            }
            HStack(spacing: 10) {
                if bookmarks.isEmpty {
                    Button(action: browse) { Label("Открыть каталог", systemImage: "square.grid.2x2") }
                } else {
                Button { Task { await alerts.check(bookmarks, force: true) } } label: {
                    HStack(spacing: 7) {
                        if alerts.checking { ProgressView().controlSize(.small) }
                        else { LibrixIcon(name: "refresh", size: 17) }
                        Text(alerts.checking ? "Проверяем…" : "Проверить")
                    }
                }.disabled(alerts.checking)
                }
                Spacer()
                if !alerts.unread.isEmpty {
                    Button("Прочитать все") { alerts.markAllRead() }
                } else if let last = alerts.lastChecked, !bookmarks.isEmpty {
                    Text("Проверено в " + last.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 12)).foregroundStyle(SmotriTheme.muted)
                }
            }.buttonStyle(LibrixButtonStyle())
        }
        .font(.system(size: 14)).foregroundStyle(.white)
        .padding(18).frame(width: 380).background(SmotriTheme.background)
        .preferredColorScheme(.dark)
    }
}
