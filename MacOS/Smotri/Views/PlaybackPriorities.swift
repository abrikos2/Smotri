import SwiftUI

struct PlaybackPriorities {
    static let voicesKey = "player.priorities.voices"
    static let playersKey = "player.priorities.players"
    static let discoveredKey = "player.priorities.discovered"
    let voices: [String]
    let players: [String]

    init(defaults: UserDefaults?) {
        voices = defaults?.stringArray(forKey: Self.voicesKey)?.compactMap(dubbingIdentity) ?? []
        players = defaults?.stringArray(forKey: Self.playersKey)?.map(normalizedPlayerName) ?? []
    }

    var enabled: Bool { !voices.isEmpty || !players.isEmpty }
    func rank(_ option: PlaybackOption) -> (Int, Int) {
        (voices.firstIndex(of: option.voiceKey) ?? voices.count,
         players.firstIndex(of: normalizedPlayerName(option.playerName)) ?? players.count)
    }

    func ordered(_ options: [PlaybackOption]) -> [PlaybackOption] {
        guard enabled else { return options }
        return options.sorted { rank($0) < rank($1) }
    }

    static func rememberAvailable(_ options: [PlaybackOption], defaults: UserDefaults?) {
        guard let defaults else { return }
        let existing = defaults.stringArray(forKey: discoveredKey) ?? []
        var seen = Set(existing.compactMap(dubbingIdentity))
        let new = options.filter(\.isNative).compactMap { option -> String? in
            guard let key = dubbingIdentity(option.studio), seen.insert(key).inserted else { return nil }
            return option.studio
        }
        if !new.isEmpty { defaults.set(Array((existing + new).suffix(250)), forKey: discoveredKey) }
    }
}

struct PlaybackPriorityEditor: View {
    private let defaults = UserDefaults.standard
    @State private var voices = UserDefaults.standard.stringArray(forKey: PlaybackPriorities.voicesKey) ?? []
    @State private var players = UserDefaults.standard.stringArray(forKey: PlaybackPriorities.playersKey) ?? []
    @State private var custom = ""

    private var studios: [String] {
        let known = defaults.stringArray(forKey: PlaybackPriorities.discoveredKey) ?? []
        var seen = Set(voices.compactMap(dubbingIdentity))
        return (known + ["AniLiberty", "AniDUB", "AniStar", "AniLibria", "Animedia", "SHIZA Project",
                         "StudioBand", "СВ-Дубль", "Reanimedia", "Persona99", "Get Smart Group"])
            .filter { name in dubbingIdentity(name).map { seen.insert($0).inserted } ?? false }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Приоритеты").font(.system(size: 20, weight: .medium))
            Text("Сначала выбирается первая доступная озвучка, затем лучший доступный плеер по вашему списку. Пустой список оставляет автоматический выбор.")
                .foregroundStyle(SmotriTheme.muted).fixedSize(horizontal: false, vertical: true)
            list("Озвучки", selected: $voices, choices: studios)
            HStack {
                TextField("Другая студия", text: $custom)
                    .textFieldStyle(.plain).padding(10).background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 5))
                    .onSubmit(addStudio)
                Button("Добавить", action: addStudio).disabled(!canAdd)
            }
            Divider()
            list("Плееры", selected: $players, choices: ["AniLiberty", "AniBoom", "CVH", "Kodik"].filter { !players.contains($0) })
            Text("Можно сменить вариант вручную во время просмотра. Недоступные варианты пропускаются.")
                .font(.caption).foregroundStyle(SmotriTheme.muted)
        }
        .onChange(of: voices) { _, value in defaults.set(value, forKey: PlaybackPriorities.voicesKey) }
        .onChange(of: players) { _, value in defaults.set(value, forKey: PlaybackPriorities.playersKey) }
    }

    private var canAdd: Bool {
        guard let id = dubbingIdentity(custom), !id.isEmpty, custom.count <= 80 else { return false }
        return !voices.compactMap(dubbingIdentity).contains(id)
    }

    private func addStudio() {
        guard canAdd else { return }
        voices.append(dubbingDisplayName(custom))
        custom = ""
    }

    private func list(_ name: String, selected: Binding<[String]>, choices: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).font(.headline)
                Spacer()
                Menu {
                    ForEach(choices, id: \.self) { item in
                        Button(item) { selected.wrappedValue.append(item) }
                    }
                } label: { Label("Выбрать", systemImage: "plus") }
                .fixedSize().disabled(choices.isEmpty).accessibilityLabel("Выбрать · " + name)
            }
            if selected.wrappedValue.isEmpty {
                Text("Автоматически").foregroundStyle(SmotriTheme.muted).frame(height: 32)
            }
            ForEach(Array(selected.wrappedValue.enumerated()), id: \.element) { index, item in
                HStack(spacing: 6) {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(SmotriTheme.muted).frame(width: 24)
                    Text(item).lineLimit(1)
                    Spacer()
                    Button { move(item, by: -1, in: selected) } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0).help("Поднять · " + item)
                    Button { move(item, by: 1, in: selected) } label: { Image(systemName: "chevron.down") }
                        .disabled(index == selected.wrappedValue.count - 1).help("Опустить · " + item)
                    Button { selected.wrappedValue.removeAll { $0 == item } } label: { Image(systemName: "xmark") }
                        .help("Убрать · " + item)
                }
                .buttonStyle(LibrixIconButtonStyle(size: 30)).padding(4)
                .background(SmotriTheme.surface, in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }

    private func move(_ item: String, by offset: Int, in selected: Binding<[String]>) {
        guard let i = selected.wrappedValue.firstIndex(of: item), selected.wrappedValue.indices.contains(i + offset) else { return }
        selected.wrappedValue.swapAt(i, i + offset)
    }
}
