import SwiftUI
import AppKit
import AVKit
import Observation

@MainActor
protocol PlaybackProviding {
    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode]
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption]
    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation
    func resolveNativeMedia(_ option: PlaybackOption) async throws -> ResolvedNativeMedia
    var discoveryDiagnostics: [String] { get }
    func invalidateCache()
}

extension PlaybackProviding {
    func resolveNativeMedia(_ option: PlaybackOption) async throws -> ResolvedNativeMedia {
        guard case .direct(let url) = try await resolve(option) else { throw URLError(.unsupportedURL) }
        return ResolvedNativeMedia(url: url, markers: option.skipMarkers)
    }

    var discoveryDiagnostics: [String] { [] }
    func invalidateCache() {}
}

/// In-memory, bounded metadata cache. No resolved stream URLs or credentials
/// are persisted. Expired entries are removed rather than used on failures.
struct PlaybackMetadataCache<Key: Hashable, Value> {
    private struct Entry {
        let value: Value
        let expires: Date
    }
    private var entries: [Key: Entry] = [:]
    let capacity: Int

    init(capacity: Int) { self.capacity = max(1, capacity) }

    mutating func value(for key: Key, now: Date = Date()) -> Value? {
        guard let entry = entries[key] else { return nil }
        guard entry.expires > now else {
            entries[key] = nil
            return nil
        }
        return entry.value
    }

    mutating func insert(_ value: Value, for key: Key, ttl: TimeInterval, now: Date = Date()) {
        entries = entries.filter { $0.value.expires > now }
        entries[key] = Entry(value: value, expires: now.addingTimeInterval(ttl))
        if entries.count > capacity {
            let overflow = entries.count - capacity
            for key in entries.sorted(by: { $0.value.expires < $1.value.expires }).prefix(overflow).map(\.key) {
                entries[key] = nil
            }
        }
    }

    mutating func remove(where predicate: (Key) -> Bool) {
        entries = entries.filter { !predicate($0.key) }
    }
}

/// Resolves provider matches once per title. A failed secondary provider does not
/// prevent the primary catalogue from being displayed.
@MainActor
final class CatalogPlaybackProvider: PlaybackProviding {
    private let hintedAnimeGo: AnimeGoTitle?
    private let hintedYummy: YummyTitle?
    private let hintedLiberty: Release?
    private var sources: [(source: CatalogPlaybackSource, episodes: [CatalogEpisode])] = []
    private let loadEpisodes: @MainActor (CatalogPlaybackSource) async throws -> [CatalogEpisode]
    private let searchAnimeGo: @MainActor (String) async throws -> [AnimeGoTitle]
    private(set) var discoveryDiagnostics: [String] = []
    private var allowLibertySearch = true
    private struct CacheKey: Hashable {
        let provider: String
        let id: String
        let animeGoHint: String?
        let yummyHint: Int?
        let libertyHint: Int?
        let accountRevision: Int
        let animeGoAccountRevision: Int
    }
    private struct EpisodeKey: Hashable {
        let title: CacheKey
        let episodeID: String
        let number: Double
    }
    private struct Snapshot {
        let episodes: [CatalogEpisode]
        let sources: [(source: CatalogPlaybackSource, episodes: [CatalogEpisode])]
        let diagnostics: [String]
    }
    private static var titles = PlaybackMetadataCache<CacheKey, Snapshot>(capacity: 24)
    private static var voices = PlaybackMetadataCache<EpisodeKey, [PlaybackOption]>(capacity: 96)
    private var activeKey: CacheKey?
    private var hadDiscoveryFailure = false
    private var hadExplicitDenial = false
    private let useSharedCache: Bool

    private func cacheKey(_ source: CatalogPlaybackSource) -> CacheKey {
        CacheKey(provider: source.metadata.provider.rawValue, id: source.metadata.providerID,
                 animeGoHint: hintedAnimeGo?.path, yummyHint: hintedYummy?.id,
                 libertyHint: hintedLiberty?.id, accountRevision: YummyAnime.shared.revision,
                 animeGoAccountRevision: AnimeGoAccount.shared.revision)
    }

    func invalidateCache() {
        guard let key = activeKey else { return }
        Self.titles.remove { $0 == key }
        Self.voices.remove { $0.title == key }
        sources = []
        activeKey = nil
    }

    init(animeGo: AnimeGoTitle? = nil, yummy: YummyTitle? = nil, liberty: Release? = nil,
         loadEpisodes: (@MainActor (CatalogPlaybackSource) async throws -> [CatalogEpisode])? = nil,
         searchAnimeGo: (@MainActor (String) async throws -> [AnimeGoTitle])? = nil) {
        hintedAnimeGo = animeGo
        hintedYummy = yummy
        hintedLiberty = liberty
        useSharedCache = loadEpisodes == nil && searchAnimeGo == nil
        self.loadEpisodes = loadEpisodes ?? { try await CatalogPlaybackAPI.episodes(for: $0) }
        self.searchAnimeGo = searchAnimeGo ?? { try await AnimeGoSearch.search($0) }
    }

    private func recordFailure(_ stage: String, _ error: Error) {
        hadDiscoveryFailure = true
        if CatalogNetwork.isExplicitDenial(error) {
            hadExplicitDenial = true
            if let key = activeKey {
                Self.titles.remove { $0 == key }
                Self.voices.remove { $0.title == key }
            }
        }
        let code = error as NSError
        let path = code.userInfo["AniLibertyPath"] as? String
        let type = code.userInfo["AniLibertyResponseType"] as? String
        let detail = path.map { " · " + $0 } ?? ""
        let response = type.map { " · " + $0 } ?? ""
        let explanation: String
        switch (code.domain, code.code) {
        case ("AniLiberty.RegionUnavailable", _):
            explanation = " · Релиз недоступен в текущем регионе (по данным сервиса)."
        case ("AniLiberty.CopyrightUnavailable", _):
            explanation = " · Сервис сообщает об ограничении правообладателя."
        case ("AniLiberty.HTTP", 404):
            explanation = " · Сервис не вернул данные релиза."
        case ("AniLiberty.UnexpectedHTML", _):
            explanation = " · Вместо JSON получена HTML-страница."
        default:
            explanation = ""
        }
        discoveryDiagnostics.append("\(stage): \(code.domain) (\(code.code))" + detail + response + explanation)
        if stage.lowercased().contains("animego"), let hint = CatalogNetwork.animeGoNetworkHint(error),
           !discoveryDiagnostics.contains(hint) {
            discoveryDiagnostics.append(hint)
        }
    }

    private func discoverAnimeGo(names: [String], matching: (AnimeGoTitle) -> Bool) async throws -> AnimeGoTitle? {
        let candidates = try await discoverCatalogCandidates(names: names, search: searchAnimeGo) {
            recordFailure("AnimeGo / поиск", $0)
        }
        let matches = candidates.filter(matching)
        let exactNames = candidates.filter { sharedCatalogName(names, $0.searchNames) }
        let unknownYear = exactNames.filter { $0.year == nil }.count
        discoveryDiagnostics.append("AnimeGo: результатов \(candidates.count), подтверждённых соответствий \(matches.count)")
        discoveryDiagnostics.append("AnimeGo: запросов \(catalogLookupNames(names).count), точных названий \(exactNames.count), без года среди точных \(unknownYear)")
        if matches.isEmpty {
            let best = candidates.map { candidate in
                (candidate, names.map { titleSearchScore(query: $0, names: candidate.searchNames) }.max() ?? 0)
            }.sorted { $0.1 > $1.1 }.prefix(3)
            let labels = best.map { "\($0.0.title.prefix(100)) [\($0.0.year.map(String.init) ?? "год неизвестен")]" }
            if !labels.isEmpty {
                discoveryDiagnostics.append("AnimeGo: ближайшие результаты (не объединены): " + labels.joined(separator: " | "))
            }
        }
        if !exactNames.isEmpty && matches.isEmpty {
            let years = Set(exactNames.compactMap(\.year)).sorted().map(String.init).joined(separator: ", ")
            discoveryDiagnostics.append("AnimeGo: годы точных результатов: " + (years.isEmpty ? "не указаны" : years))
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func discoverYummy(names: [String], matching: (YummyTitle) -> Bool) async throws -> YummyTitle? {
        guard YummyAnime.shared.hasKey else {
            discoveryDiagnostics.append("YummyAnime: поиск недоступен без ключа приложения")
            return nil
        }
        let candidates = try await discoverCatalogCandidates(names: names, search: { try await YummyAnime.shared.search($0) }) {
            recordFailure("YummyAnime / поиск", $0)
        }
        let matches = candidates.filter(matching)
        discoveryDiagnostics.append("YummyAnime: результатов \(candidates.count), подтверждённых соответствий \(matches.count)")
        return matches.count == 1 ? matches.first : nil
    }

    private func libertySearch(_ query: String) async throws -> [Release] {
        do { return try await AniAPI.searchReleases(query) }
        catch {
            try Task.checkCancellation()
            if CatalogNetwork.isExplicitDenial(error) { allowLibertySearch = false }
            recordFailure("AniLiberty / поиск", error)
            return []
        }
    }

    func episodes(for requestedSource: CatalogPlaybackSource) async throws -> [CatalogEpisode] {
        let key = cacheKey(requestedSource)
        if case .aniLiberty(let release) = requestedSource, let error = release.availabilityError {
            activeKey = key
            invalidateCache()
            throw error
        }
        activeKey = key
        hadDiscoveryFailure = false
        hadExplicitDenial = false
        if useSharedCache, let cached = Self.titles.value(for: key) {
            sources = cached.sources
            discoveryDiagnostics = cached.diagnostics
            return cached.episodes
        }
        Self.voices.remove { $0.title == key }
        sources = []
        discoveryDiagnostics = []
        allowLibertySearch = true
        var source = requestedSource
        if case .yummy(let title) = requestedSource {
            // The search result is a summary; fetch the detail before cross-catalogue
            // matching. Failure must not prevent use of the original catalogue.
            do {
                let detail = try await YummyAnime.shared.detail(for: title)
                try Task.checkCancellation()
                source = .yummy(detail)
                discoveryDiagnostics.append("YummyAnime: полная карточка получена; вариантов названия \(catalogLookupNames(detail.catalogTitleNames).count), год \(detail.year.map(String.init) ?? "не указан")")
            } catch {
                try Task.checkCancellation()
                recordFailure("YummyAnime / полная карточка", error)
            }
        }
        var primaryError: Error?
        let primary: [CatalogEpisode]
        do {
            primary = try await loadEpisodes(source)
        } catch {
            primaryError = error; primary = []
            if case .aniLiberty(let release) = source {
                recordFailure("AniLiberty #\(release.id) / серии", error)
            } else {
                recordFailure(source.metadata.provider.rawValue + " / серии", error)
            }
        }
        try Task.checkCancellation()
        sources = [(source, primary)]
        var liberty: Release?
        switch source {
        case .aniLiberty(let release):
            liberty = release
        case .animeGo(let title):
            if let hintedLiberty, matches(hintedLiberty, title) { liberty = hintedLiberty }
            else {
                var candidates = try await libertySearch(title.title)
                if let english = title.english, candidates.filter({ matches($0, title) }).isEmpty {
                    try Task.checkCancellation()
                    candidates += try await libertySearch(english)
                }
                var seen = Set<Int>()
                let distinct = candidates.filter { seen.insert($0.id).inserted }
                liberty = uniqueMatch(distinct, where: { matches($0, title) })
            }
        case .yummy(let title):
            if let hintedLiberty, matchesYummy(hintedLiberty, title) { liberty = hintedLiberty }
            else {
                var candidates = try await libertySearch(title.title)
                if candidates.filter({ matchesYummy($0, title) }).isEmpty {
                    try Task.checkCancellation()
                    for name in catalogLookupNames(title.catalogTitleNames).dropFirst() {
                        if !allowLibertySearch { break }
                        candidates += try await libertySearch(name)
                    }
                    if !candidates.contains(where: { matchesYummy($0, title) }), allowLibertySearch {
                        candidates += try await libertySearch(title.alias)
                    }
                    if !candidates.contains(where: { matchesYummy($0, title) }), allowLibertySearch {
                        do {
                            let detail = try await AniAPI.releaseByAlias(title.alias)
                            if matchesYummy(detail, title) { candidates.append(detail) }
                        } catch {
                            try Task.checkCancellation()
                            if CatalogNetwork.isExplicitDenial(error) { allowLibertySearch = false }
                            recordFailure("AniLiberty / поиск по alias", error)
                        }
                    }
                }
                var seen = Set<Int>()
                let distinct = candidates.filter { seen.insert($0.id).inserted }
                liberty = uniqueMatch(distinct, where: { matchesYummy($0, title) })
            }
        }
        try Task.checkCancellation()
        if liberty == nil { discoveryDiagnostics.append("AniLiberty: точное соответствие релиза не найдено") }
        var additional: [CatalogPlaybackSource] = []
        // Each external catalogue is searched against the original selected
        // title, never through an intermediary whose identity may be incomplete.
        switch source {
        case .aniLiberty(let release):
            if let hintedAnimeGo, matches(release, hintedAnimeGo) {
                additional.append(.animeGo(hintedAnimeGo))
            } else if let match = try await discoverAnimeGo(names: [release.name.main, release.name.english].compactMap { $0 },
                                                             matching: { matches(release, $0) }) {
                additional.append(.animeGo(match))
            }
            if let hintedYummy, matchesYummy(release, hintedYummy) {
                additional.append(.yummy(hintedYummy))
            } else if YummyAnime.shared.hasKey {
                var byID: [YummyTitle] = []
                if let id = release.shikimori?.id {
                    do { byID = try await YummyAnime.shared.titles(shikimoriID: id) }
                    catch { try Task.checkCancellation(); recordFailure("YummyAnime / внешний ID", error) }
                }
                if let match = uniqueMatch(byID, where: { matchesYummy(release, $0) }) {
                    additional.append(.yummy(match))
                } else if let match = try await discoverYummy(names: [release.name.main, release.name.english].compactMap { $0 },
                                                               matching: { matchesYummy(release, $0) }) {
                    additional.append(.yummy(match))
                }
            } else {
                discoveryDiagnostics.append("YummyAnime: поиск недоступен без ключа приложения")
            }
        case .yummy(let title):
            if let hintedAnimeGo, matchesExternalTitles(hintedAnimeGo, title) {
                additional.append(.animeGo(hintedAnimeGo))
            } else if let match = try await discoverAnimeGo(names: title.catalogTitleNames,
                                                             matching: { matchesExternalTitles($0, title) }) {
                additional.append(.animeGo(match))
            }
            if let liberty { additional.append(.aniLiberty(liberty)) }
        case .animeGo(let title):
            if let hintedYummy, matchesExternalTitles(title, hintedYummy) {
                additional.append(.yummy(hintedYummy))
            } else if let match = try await discoverYummy(names: title.searchNames,
                                                           matching: { matchesExternalTitles(title, $0) }) {
                additional.append(.yummy(match))
            }
            if let liberty { additional.append(.aniLiberty(liberty)) }
        }
        var merged = primary
        for candidate in additional {
            try Task.checkCancellation()
            do {
                let episodes = try await loadEpisodes(candidate)
                try Task.checkCancellation()
                sources.append((candidate, episodes))
                merged = mergeCatalogEpisodes(primary: merged, additional: episodes)
                if case .aniLiberty = candidate, !episodes.contains(where: { !$0.options.isEmpty }) {
                    discoveryDiagnostics.append("AniLiberty: нет прямых вариантов в эпизодах")
                }
            } catch {
                try Task.checkCancellation()
                let label: String
                switch candidate {
                case .aniLiberty(let release): label = "AniLiberty #\(release.id)"
                case .animeGo: label = "AnimeGo"
                case .yummy: label = "YummyAnime"
                }
                recordFailure(label + " / серии", error)
            }
        }
        if merged.isEmpty, let primaryError { throw primaryError }
        try Task.checkCancellation()
        if useSharedCache, !merged.isEmpty, !hadExplicitDenial,
           cacheKey(requestedSource) == key {
            let snapshot = Snapshot(episodes: merged, sources: sources, diagnostics: discoveryDiagnostics)
            Self.titles.insert(snapshot, for: key, ttl: hadDiscoveryFailure ? 15 : 90)
        }
        return merged
    }

    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] {
        let key = cacheKey(source)
        let episodeKey = EpisodeKey(title: key, episodeID: episode.id, number: episode.number)
        if useSharedCache, activeKey == key, !hadExplicitDenial,
           let cached = Self.voices.value(for: episodeKey) { return cached }
        var result = episode.options
        var lastError: Error?
        let candidates = sources.isEmpty ? [(source: source, episodes: [episode])] : sources
        // CVH uses only Yummy episode references, not AnimeGo's result.
        // Discover the two providers concurrently instead of adding their network delays.
        let siblings = candidates.filter { candidate in
            if case .yummy = candidate.source { return true }
            return false
        }.flatMap { $0.episodes }
        async let cvhOptions = CVHPlaybackAPI.additionalVoices(episode.options, episode: episode.number, siblings: siblings)
        for candidate in candidates {
            guard candidate.source.metadata.provider == .animeGo else { continue }
            guard let matchedEpisode = candidate.episodes.first(where: { $0.number == episode.number }) else {
                discoveryDiagnostics.append("AnimeGo / серия \(episode.number): номер не подтверждён списком серий источника")
                continue
            }
            do {
                let variants = try await CatalogPlaybackAPI.options(for: matchedEpisode, source: candidate.source)
                try Task.checkCancellation()
                let nativeCount = variants.filter(\.isNative).count
                discoveryDiagnostics.append("\(candidate.source.metadata.provider.rawValue) / серия \(episode.number): вариантов \(variants.count), нативных \(nativeCount), веб-вариантов \(variants.count - nativeCount)")
                result += variants
            } catch {
                try Task.checkCancellation()
                recordFailure("AnimeGo / озвучки", error)
                lastError = error
            }
        }
        do {
            result += try await cvhOptions
        } catch {
            try Task.checkCancellation()
            recordFailure("CVH / озвучки", error)
            lastError = error
        }
        if result.isEmpty, let lastError { throw lastError }
        try Task.checkCancellation()
        // Keep advertised studios in the catalog even if no native stream is available.
        let ordered = orderedPlaybackOptions(result)
        if useSharedCache, activeKey == key, cacheKey(source) == key, !hadExplicitDenial, !ordered.isEmpty {
            Self.voices.insert(ordered, for: episodeKey, ttl: lastError == nil ? 90 : 15)
        }
        return ordered
    }

    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation {
        if option.isNative {
            return .direct(try await resolveNativeMedia(option).url)
        }
        return option.location
    }

    func resolveNativeMedia(_ option: PlaybackOption) async throws -> ResolvedNativeMedia {
        do {
            if case .deferred(let reference) = option.location, reference.resolver == .kodik {
                return try await KodikPlaybackAPI.streamWithMarkers(for: reference)
            }
            guard case .direct(let url) = try await CatalogPlaybackAPI.resolve(option) else {
                throw URLError(.unsupportedURL)
            }
            return ResolvedNativeMedia(url: url, markers: option.skipMarkers)
        } catch {
            if CatalogNetwork.isExplicitDenial(error) {
                hadExplicitDenial = true
                if let key = activeKey {
                    Self.titles.remove { $0 == key }
                    Self.voices.remove { $0.title == key }
                }
            }
            throw error
        }
    }
}

/// Owns the lifecycle of a selected episode independently of its source.
@MainActor
@Observable
final class PlaybackSession {
    let source: CatalogPlaybackSource
    let player = AVPlayer()
    private let history: WatchHistory
    private let provider: any PlaybackProviding
    private var requestID = UUID()
    private let prepare: @MainActor (URL, AVPlayer, Double, Bool) async throws -> Void
    var failedOptionIDs = Set<String>()
    var verifiedOptionIDs = Set<String>()
    var optionFailures: [String: String] = [:]
    var playbackNotice: String?
    private var lastKnownPosition = 0.0
    private let preferenceDefaults: UserDefaults?
    private var preferredStudio: String?
    private var preferredProvider: String?

    private var voicePreferenceKey: String {
        let metadata = source.metadata
        if let id = metadata.shikimoriID { return "player.titleVoice.shiki.\(id)" }
        return "player.titleVoice.\(metadata.provider.rawValue).\(metadata.providerID)"
    }

    private func rememberVoice(_ option: PlaybackOption) {
        preferredStudio = option.voiceKey
        preferredProvider = option.providerID.rawValue
        preferenceDefaults?.set(["studio": option.voiceKey, "provider": option.providerID.rawValue], forKey: voicePreferenceKey)
    }

    private func rememberedOption() -> PlaybackOption? {
        guard let studio = preferredStudio else { return nil }
        return nativeOptions.first { $0.voiceKey == studio && $0.providerID.rawValue == preferredProvider }
            ?? nativeOptions.first { $0.voiceKey == studio }
    }

    var episodes: [CatalogEpisode] = []
    var selectedEpisode: CatalogEpisode?
    var options: [PlaybackOption] = []
    var selectedOption: PlaybackOption?
    var nativeOptions: [PlaybackOption] { options.filter(\.isNative) }
    var selectedSkipMarkers: PlaybackSkipMarkers {
        if let marks = selectedOption?.skipMarkers, marks.hasMarkers { return marks }
        return PlaybackSkipMarkers(opening: selectedEpisode?.opening, ending: selectedEpisode?.ending)
    }
    var selectedSkipMarkersVerified: Bool {
        selectedOption?.skipMarkers?.hasMarkers == true || selectedOption?.providerID == .aniLiberty
    }
    // Kept for compatibility with the existing tests; native playback never sets an embed URL.
    var embeddedURL: URL?
    var loading = false
    var error: String?
    var showingPlayer = false
    var voiceGroups: [PlaybackVoiceGroup] { playbackVoiceGroups(options) }
    var showUnavailableVoices = false
    var unavailableVoiceCount: Int {
        voiceGroups.filter { !isVoiceAvailable($0) }.count
    }
    var visibleVoiceGroups: [PlaybackVoiceGroup] {
        voiceGroups.filter { showUnavailableVoices || isVoiceAvailable($0) }
    }
    func isVoiceAvailable(_ group: PlaybackVoiceGroup) -> Bool {
        preferredOption(for: group) != nil
    }
    var selectedVoiceGroup: PlaybackVoiceGroup? {
        voiceGroups.first { $0.id == selectedOption?.voiceKey }
    }

    func preferredOption(for group: PlaybackVoiceGroup) -> PlaybackOption? {
        let native = group.variants.filter { $0.isNative && !failedOptionIDs.contains($0.id) }
        if let selectedOption, selectedOption.voiceKey == group.id,
           let current = native.first(where: { $0.id == selectedOption.id }) { return current }
        return native.first { verifiedOptionIDs.contains($0.id) }
            ?? native.first { $0.engine == .directMedia }
            ?? native.first
    }

    init(source: CatalogPlaybackSource, provider: (any PlaybackProviding)? = nil,
         history: WatchHistory? = nil, autoStart: Bool = false,
         voiceDefaults: UserDefaults? = nil,
         prepare: (@MainActor (URL, AVPlayer, Double, Bool) async throws -> Void)? = nil) {
        self.source = source
        self.provider = provider ?? CatalogPlaybackProvider()
        self.history = history ?? WatchHistory.shared
        self.preferenceDefaults = voiceDefaults ?? (history == nil ? .standard : nil)
        self.showingPlayer = autoStart
        self.loading = autoStart
        self.prepare = prepare ?? { url, player, position, autoplay in
            try await DirectPlaybackPreparation.start(url, player: player, position: position, autoplay: autoplay)
        }
        let stored = preferenceDefaults?.dictionary(forKey: voicePreferenceKey)
        preferredStudio = stored?["studio"] as? String
        preferredProvider = stored?["provider"] as? String
    }

    private(set) var animeGoDescription: String?

    var presentation: TitlePresentation {
        TitlePresentation(source.metadata, descriptionOverride: animeGoDescription)
    }

    /// The synopsis is optional metadata; loading or failing to load it must
    /// never delay episode discovery or native playback.
    func loadDescription(fetch: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async {
        guard case .animeGo(let title) = source, animeGoDescription == nil else { return }
        do {
            let value = try await AnimeGoSearch.description(for: title, fetch: fetch)
            guard !Task.isCancelled else { return }
            animeGoDescription = value
        } catch {
            // The description is optional. Leave playback and its errors alone.
        }
    }

    var shikimoriID: Int? { source.metadata.shikimoriID }


    func voiceFailureDetail(for group: PlaybackVoiceGroup) -> String? {
        let failures = group.variants.compactMap { option -> String? in
            let reason: String
            if let failure = optionFailures[option.id] {
                reason = failure
            } else if let reference = option.webReference {
                if normalizedPlayerName(reference.player) == "Kodik", let url = reference.embedURL {
                    if !KodikPlaybackAPI.supports(url) {
                        reason = "Формат ссылки Kodik не поддерживается нативным адаптером"
                    } else {
                        reason = "Нет подтверждённого контекста источника для нативного запуска"
                    }
                } else {
                    reason = "Источник предоставил только веб-плеер; прямой поток не предоставлен"
                }
            } else { return nil }
            return option.providerID.rawValue + " · " + option.playerName + ": " + reason
        }
        let unique = Array(Set(failures)).sorted()
        return unique.isEmpty ? nil : unique.joined(separator: "; ")
    }

    var voiceFailureReport: String {
        voiceGroups.compactMap { group in
            voiceFailureDetail(for: group).map { group.name + ": " + $0 }
        }.joined(separator: "\n")
    }

    /// Copy the complete discovery report even when another provider plays,
    /// or when AnimeGo never returned any voice options.
    var completeDiagnosticReport: String {
        let providers = Set(options.map { $0.providerID.rawValue }).sorted().joined(separator: ", ")
        let voices = voiceFailureReport
        let counts = Dictionary(grouping: options, by: \.providerID).map { provider, variants in
            "\(provider.rawValue): всего \(variants.count), нативных \(variants.filter(\.isNative).count)"
        }.sorted()
        let context = [
            "Тайтл: " + source.metadata.title,
            "Основной источник: " + source.metadata.provider.rawValue,
            "Серия: " + (selectedEpisode.map { String($0.number) } ?? "не выбрана"),
            "Выбранный источник: " + (selectedOption?.providerID.rawValue ?? "нет")
        ]
        let diagnostics = context + counts + provider.discoveryDiagnostics
            + (voices.isEmpty ? [] : ["Причины по озвучкам:\n" + voices])
        return makePlaybackDiagnosticReport(error: error ?? playbackNotice ?? "Диагностика воспроизведения",
                                            discovery: diagnostics, providers: providers, optionCount: nativeOptions.count)
    }

    var playbackDiagnosticReport: String? {
        error == nil ? nil : completeDiagnosticReport
    }

    var playbackErrorSummary: String? {
        guard let error else { return nil }
        let summary = playbackFailureSummary(error: error, diagnostics: provider.discoveryDiagnostics)
        if provider.discoveryDiagnostics.contains(CatalogNetwork.animeGoVPNHint) {
            return summary + "\n" + CatalogNetwork.animeGoVPNHint
        }
        return summary
    }

    var bookmark: BookmarkTitle {
        switch source {
        case .aniLiberty(let release):
            BookmarkTitle(id: release.shikimori?.id.map { "shiki:\($0)" } ?? "liberty:\(release.id)",
                          source: "AniLiberty", sourceID: String(release.id), title: release.name.main,
                          poster: release.posterURL?.absoluteString, category: .planned)
        case .animeGo(let title):
            BookmarkTitle(id: "animego:" + title.path, source: "AnimeGo", sourceID: title.path,
                          title: title.title, poster: title.posterURL?.absoluteString, category: .planned)
        case .yummy(let title):
            BookmarkTitle(id: title.remoteIDs?.shikimoriID.map { "shiki:\($0)" } ?? "yummy:\(title.id)",
                          source: "YummyAnime", sourceID: String(title.id), title: title.title,
                          poster: title.posterURL?.absoluteString, category: .planned, yummyID: title.id)
        }
    }

    private var historyID: Int? {
        switch source {
        case .aniLiberty(let release): release.id
        case .animeGo(let title): title.path.split(separator: "-").last.flatMap { Int($0) }.map { -$0 }
        case .yummy(let title): title.id > 0 ? Int.min + title.id : nil
        }
    }

    private func historyEpisodeID(_ episode: CatalogEpisode) -> String {
        switch source {
        case .aniLiberty:
            return episode.id.hasPrefix("aniliberty:") ? String(episode.id.dropFirst("aniliberty:".count)) : episode.id
        case .animeGo:
            return episode.number.formatted(.number.locale(Locale(identifier: "en_US_POSIX")))
        case .yummy:
            return episode.id
        }
    }

    var titleProgress: WatchProgress? {
        historyID.flatMap { history.progress(for: $0) }
    }

    var completedEpisodeIDs: Set<String> {
        guard let progress = titleProgress else { return [] }
        return Set(episodes.filter { progress.isCompleted(historyEpisodeID($0)) }.map(\.id))
    }

    var episodeProgress: [String: Double] {
        guard let progress = titleProgress else { return [:] }
        return Dictionary(episodes.compactMap { episode -> (String, Double)? in
            guard let saved = progress.position(for: historyEpisodeID(episode)), saved.fraction > 0 else { return nil }
            return (episode.id, saved.fraction)
        }, uniquingKeysWith: { first, _ in first })
    }

    func resetTitleHistory() {
        guard let id = historyID, !showingPlayer, !loading else { return }
        history.reset(releaseID: id)
        lastKnownPosition = 0
        selectedEpisode = nil
    }

    func load() async {
        let current = requestID
        loading = true
        error = nil
        defer { if requestID == current { loading = false } }
        do {
            let result = try await provider.episodes(for: source)
            guard requestID == current, !Task.isCancelled else { return }
            episodes = result
        } catch {
            guard requestID == current, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    /// The player is already visible while its saved episode is being loaded.
    /// Closing it during loading must not reopen it when discovery completes.
    func startPlaybackFromHistory() async {
        guard showingPlayer else { return }
        let current = requestID
        await load()
        guard requestID == current, showingPlayer, !Task.isCancelled, error == nil else { return }
        guard !episodes.isEmpty else {
            error = "Не удалось найти серии для сохранённого тайтла."
            return
        }
        await openPreferredEpisode()
    }

    func openPreferredEpisode() async {
        let savedNumber = historyID.flatMap { history.progress(for: $0)?.episodeNumber }
        if let episode = episodes.first(where: { $0.number == savedNumber }) ?? episodes.first {
            await open(episode)
        }
    }

    private func restartCompletedHistory(for episode: CatalogEpisode) {
        guard let id = historyID else { return }
        history.restartCompletedEpisode(releaseID: id, episodeID: historyEpisodeID(episode), episodeNumber: episode.number)
    }

    func open(_ episode: CatalogEpisode) async {
        if selectedEpisode?.id == episode.id, player.currentItem?.status == .readyToPlay {
            showingPlayer = true
            if titleProgress?.isCompleted(historyEpisodeID(episode)) == true {
                let current = requestID
                let item = player.currentItem
                loading = true
                player.pause()
                let finished = await player.seek(to: .zero)
                guard requestID == current, player.currentItem === item, !Task.isCancelled else { return }
                if finished {
                    restartCompletedHistory(for: episode)
                    lastKnownPosition = 0
                }
                loading = false
            }
            player.play()
            return
        }
        let previousVoice = selectedOption
        saveProgress()
        let current = UUID()
        requestID = current
        player.pause()
        player.replaceCurrentItem(with: nil)
        embeddedURL = nil
        selectedEpisode = episode
        selectedOption = nil
        options = []
        failedOptionIDs = []
        verifiedOptionIDs = []
        optionFailures = [:]
        playbackNotice = nil
        lastKnownPosition = 0
        showingPlayer = true
        loading = true
        error = nil
        do {
            let result = try await provider.options(for: episode, source: source)
            guard requestID == current, !Task.isCancelled else { return }
            options = orderedPlaybackOptions(result)
            let saved = historyID.flatMap { history.progress(for: $0) }
            let savedOption = saved.flatMap { progress in
                nativeOptions.first { savedName($0) == progress.voice }
            }
            let preferred = previousVoice.flatMap { previous in
                nativeOptions.first { $0.voiceKey == previous.voiceKey && $0.providerID == previous.providerID && $0.quality == previous.quality }
                ?? nativeOptions.first { $0.voiceKey == previous.voiceKey }
            }
            let sourceDefault = nativeOptions.first { $0.providerID == source.metadata.provider }
            let remembered = rememberedOption()
            if let option = remembered ?? preferred ?? savedOption ?? sourceDefault ?? nativeOptions.first {
                let position = saved?.resumePosition(for: historyEpisodeID(episode)) ?? 0
                lastKnownPosition = position
                await tryCandidates(option, position: position, autoplay: true, request: current, allowOtherVoices: true,
                                    preferExactFirst: remembered != nil || preferred != nil || savedOption != nil)
                if requestID == current, !Task.isCancelled, error == nil, selectedOption != nil {
                    restartCompletedHistory(for: episode)
                }
            } else {
                error = options.isEmpty
                    ? "Источники не вернули вариантов для этой серии."
                    : "Источники вернули \(options.count) вариантов, но ни одного совместимого нативного потока."
            }
        } catch {
            guard requestID == current, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        if requestID == current { loading = false }
    }

    func select(_ option: PlaybackOption) async {
        guard !loading, option.isNative else { return }
        // Selecting the current variant is a no-op, even when playback is paused.
        // Do not replace the AVPlayerItem or request another temporary stream.
        guard selectedOption?.id != option.id || player.currentItem?.status == .failed else { return }
        saveProgress()
        let currentPosition = player.currentTime().seconds
        let position = player.currentItem != nil && currentPosition.isFinite && currentPosition >= 0 ? currentPosition : lastKnownPosition
        lastKnownPosition = position
        let previousItem = player.currentItem
        let previousOption = selectedOption
        let autoplay = previousItem == nil || player.rate != 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        let current = UUID()
        requestID = current
        loading = true
        error = nil
        playbackNotice = nil
        await tryCandidates(option, position: position, autoplay: autoplay, request: current, allowOtherVoices: false)
        guard requestID == current, !Task.isCancelled else { return }
        if error != nil, let previousItem, let previousOption, !failedOptionIDs.contains(previousOption.id) {
            player.replaceCurrentItem(with: previousItem)
            selectedOption = previousOption
            await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            guard requestID == current, !Task.isCancelled else { return }
            if autoplay { player.play() }
            let reason = optionFailures[option.id].map { " (" + $0 + ")" } ?? ""
            playbackNotice = "Озвучка \(option.studio) недоступна\(reason). Продолжаем \(previousOption.studio)."
            error = nil
        }
        if let selectedOption, selectedOption.voiceKey == option.voiceKey, error == nil {
            rememberVoice(selectedOption)
        }
        loading = false
    }

    func retryUnavailable(voiceKey: String? = nil) async {
        guard !loading else { return }
        guard let episode = selectedEpisode else {
            if showingPlayer {
                provider.invalidateCache()
                await startPlaybackFromHistory()
            }
            return
        }
        let preferred = voiceKey.flatMap { key in nativeOptions.first { $0.voiceKey == key } }
            ?? selectedOption ?? nativeOptions.first
        let previousItem = player.currentItem
        let previousOption = selectedOption
        let currentPosition = player.currentTime().seconds
        if previousItem != nil, currentPosition.isFinite, currentPosition >= 0 { lastKnownPosition = currentPosition }
        let position = lastKnownPosition
        let autoplay = previousItem == nil || player.rate != 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        saveProgress()
        let current = UUID()
        requestID = current
        loading = true
        error = nil
        playbackNotice = nil
        failedOptionIDs.removeAll()
        verifiedOptionIDs.removeAll()
        optionFailures.removeAll()
        provider.invalidateCache()
        do {
            let refreshed = try await provider.episodes(for: source)
            guard requestID == current, !Task.isCancelled else { return }
            if let match = refreshed.first(where: { $0.number == episode.number }) {
                let freshOptions = try await provider.options(for: match, source: source)
                guard requestID == current, !Task.isCancelled else { return }
                episodes = refreshed
                selectedEpisode = match
                options = orderedPlaybackOptions(freshOptions)
            }
        } catch {
            guard requestID == current, !Task.isCancelled else { return }
        }
        guard requestID == current, !Task.isCancelled else { return }
        let matched = preferred.flatMap { old in
            nativeOptions.first { $0.id == old.id } ?? nativeOptions.first { $0.voiceKey == old.voiceKey }
        }
        let choice = voiceKey == nil ? (matched ?? nativeOptions.first) : nativeOptions.first { $0.voiceKey == voiceKey }
        if let choice {
            await tryCandidates(choice, position: position, autoplay: autoplay, request: current, allowOtherVoices: voiceKey == nil)
        } else {
            error = "Для этой серии нет доступных вариантов воспроизведения."
        }
        guard requestID == current, !Task.isCancelled else { return }
        if error != nil, let previousItem, let previousOption, previousItem.status == .readyToPlay {
            player.replaceCurrentItem(with: previousItem)
            selectedOption = previousOption
            // A successful existing item can keep playing even if a partial
            // catalogue refresh omitted its provider. Keep its menu row too.
            if !options.contains(where: { $0.id == previousOption.id }) {
                options = orderedPlaybackOptions(options + [previousOption])
            }
            await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            guard requestID == current, !Task.isCancelled else { return }
            if autoplay { player.play() }
            failedOptionIDs.remove(previousOption.id)
            optionFailures[previousOption.id] = nil
            verifiedOptionIDs.insert(previousOption.id)
            let reason = preferred.flatMap { optionFailures[$0.id] }.map { " (" + $0 + ")" } ?? ""
            playbackNotice = "Проверка новых ссылок не удалась\(reason). Продолжаем предыдущий поток."
            error = nil
        }
        loading = false
    }

    func recoverFailedItem(force: Bool = false) async {
        guard showingPlayer, !loading, let selectedOption, force || player.currentItem?.status == .failed else { return }
        failedOptionIDs.insert(selectedOption.id)
        verifiedOptionIDs.remove(selectedOption.id)
        if let failure = player.currentItem?.error { optionFailures[selectedOption.id] = Self.failureCode(failure) }
        else { optionFailures[selectedOption.id] = "AVPlayerItem: поток прерван" }
        let seconds = player.currentTime().seconds
        if seconds.isFinite, seconds > 0 { lastKnownPosition = seconds }
        let current = UUID()
        requestID = current
        loading = true
        await tryCandidates(selectedOption, position: lastKnownPosition, autoplay: true, request: current, allowOtherVoices: true)
        if requestID == current { loading = false }
    }

    private struct ResolvedCandidate: Sendable {
        let index: Int
        let url: URL?
        let failure: String?
        var markers: PlaybackSkipMarkers? = nil
    }

    private func resolveCandidate(_ option: PlaybackOption, index: Int) async -> ResolvedCandidate {
        do {
            try Task.checkCancellation()
            let media = try await withThrowingTaskGroup(of: ResolvedNativeMedia.self) { group in
                group.addTask { @MainActor in try await self.provider.resolveNativeMedia(option) }
                group.addTask {
                    try await Task.sleep(for: .seconds(7))
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw URLError(.resourceUnavailable) }
                return first
            }
            let url = media.url
            guard url.scheme?.lowercased() == "https", url.host != nil else {
                throw URLError(.unsupportedURL)
            }
            try Task.checkCancellation()
            return ResolvedCandidate(index: index, url: url, failure: nil, markers: media.markers)
        } catch {
            return ResolvedCandidate(index: index, url: nil, failure: Self.failureCode(error))
        }
    }

    private func recordCandidateFailure(_ option: PlaybackOption, reason: String) {
        failedOptionIDs.insert(option.id)
        verifiedOptionIDs.remove(option.id)
        optionFailures[option.id] = reason
    }

    /// The AVPlayer must never be mutated by competing network tasks.
    private func playResolved(_ resolved: ResolvedCandidate, option: PlaybackOption,
                              preferred: PlaybackOption, position: Double, autoplay: Bool,
                              request: UUID) async -> Bool {
        guard requestID == request, !Task.isCancelled else { return false }
        guard let url = resolved.url else {
            recordCandidateFailure(option, reason: "Получение потока: " + (resolved.failure ?? "нет потока"))
            return false
        }
        do {
            player.pause()
            embeddedURL = nil
            try await prepare(url, player, position, autoplay)
            guard requestID == request, !Task.isCancelled else { return false }
            var selected = option
            if let markers = resolved.markers, markers.hasMarkers {
                selected.skipMarkers = markers
                if let index = options.firstIndex(where: { $0.id == option.id }) {
                    options[index] = selected
                }
            }
            selectedOption = selected
            if preferredStudio == nil { rememberVoice(selected) }
            verifiedOptionIDs.insert(option.id)
            failedOptionIDs.remove(option.id)
            optionFailures[option.id] = nil
            error = nil
            if option.id != preferred.id {
                playbackNotice = "Выбран доступный вариант: \(option.studio) · \(option.qualityLabel)."
            }
            return true
        } catch {
            guard requestID == request, !Task.isCancelled else { return false }
            recordCandidateFailure(option, reason: "AVPlayer: " + Self.failureCode(error))
            return false
        }
    }

    /// Resolve up to four independent alternatives concurrently, then try
    /// resolved URLs as they arrive. Only one URL is ever handed to AVPlayer
    /// at a time; cancel outstanding lookups when playback is confirmed.
    private func tryParallelCandidates(_ candidates: [PlaybackOption], preferred: PlaybackOption,
                                       position: Double, autoplay: Bool, request: UUID) async -> Bool {
        guard !candidates.isEmpty else { return false }
        return await withTaskGroup(of: ResolvedCandidate.self) { group in
            var next = 0
            let limit = min(4, candidates.count)
            for index in 0..<limit {
                let option = candidates[index]
                group.addTask { @MainActor in await self.resolveCandidate(option, index: index) }
                next += 1
            }
            while let resolved = await group.next() {
                guard requestID == request, !Task.isCancelled else {
                    group.cancelAll()
                    return false
                }
                let option = candidates[resolved.index]
                if await playResolved(resolved, option: option, preferred: preferred,
                                      position: position, autoplay: autoplay, request: request) {
                    group.cancelAll()
                    return true
                }
                if next < candidates.count, requestID == request, !Task.isCancelled {
                    let index = next
                    let option = candidates[index]
                    group.addTask { @MainActor in await self.resolveCandidate(option, index: index) }
                    next += 1
                }
            }
            return false
        }
    }

    private func tryCandidates(_ preferred: PlaybackOption, position: Double, autoplay: Bool,
                               request: UUID, allowOtherVoices: Bool,
                               preferExactFirst: Bool = true) async {
        var candidates = playbackCandidates(preferred: preferred, options: options,
                                            failedIDs: failedOptionIDs, allowOtherVoices: allowOtherVoices)
        // Keep the user's explicit/history choice ahead of alternatives.
        // On initial automatic selection, a direct URL needs no discovery;
        // otherwise race the first available group instead of waiting serially.
        if let first = candidates.first, preferExactFirst || first.engine == .directMedia {
            candidates.removeFirst()
            let resolved = await resolveCandidate(first, index: 0)
            if await playResolved(resolved, option: first, preferred: preferred,
                                  position: position, autoplay: autoplay, request: request) { return }
        }
        guard requestID == request, !Task.isCancelled else { return }
        let same = candidates.filter { $0.voiceKey == preferred.voiceKey }
        // When a studio has alternate native variants, exhaust those before
        // switching to a different studio. A failed provider is not a failed voice.
        let hasStudioAlternatives = options.filter { $0.isNative && $0.voiceKey == preferred.voiceKey }.count > 1
        if preferExactFirst || hasStudioAlternatives {
            if await tryParallelCandidates(same, preferred: preferred, position: position,
                                           autoplay: autoplay, request: request) { return }
            candidates.removeAll { $0.voiceKey == preferred.voiceKey }
        }
        guard requestID == request, !Task.isCancelled else { return }
        if await tryParallelCandidates(candidates, preferred: preferred, position: position,
                                       autoplay: autoplay, request: request) { return }
        guard requestID == request, !Task.isCancelled else { return }
        player.pause()
        player.replaceCurrentItem(with: nil)
        selectedOption = nil
        let details = options.compactMap { option -> String? in
            guard let code = optionFailures[option.id] else { return nil }
            return "\(option.studio) · \(option.providerID.rawValue) · \(option.qualityLabel): \(code)"
        }
        let providers = Set(options.map { $0.providerID.rawValue }).sorted().joined(separator: ", ")
        let discovery = provider.discoveryDiagnostics.prefix(4).joined(separator: "\n")
        error = "Не удалось открыть ни один из проверенных вариантов. Выберите другую озвучку или повторите проверку."
            + "\nПолучены потоки: " + (providers.isEmpty ? "нет" : providers)
            + (discovery.isEmpty ? "" : "\n" + discovery)
            + (details.isEmpty ? "" : "\n" + details.prefix(4).joined(separator: "\n"))
    }

    private static func failureCode(_ error: Error) -> String {
        let failure = error as NSError
        if failure.domain == "CVH.RegionUnavailable" { return "CVH вернул пустой плейлист с флагом 5; источник сообщает о недоступности" }
        // Intentionally omit localized descriptions, URL query strings, and credentials.
        return "\(failure.domain) (\(failure.code))"
    }

    func closePlayer() {
        saveProgress()
        requestID = UUID()
        loading = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        embeddedURL = nil
        showingPlayer = false
    }

    func stop() {
        closePlayer()
    }

    func saveProgress() {
        guard let id = historyID, let episode = selectedEpisode, let option = selectedOption,
              !loading, player.currentItem?.status == .readyToPlay else { return }
        let seconds = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? 0
        guard seconds.isFinite, seconds >= 0 else { return }
        lastKnownPosition = seconds
        let episodeID = historyEpisodeID(episode)
        var completed = history.progress(for: id)?.completedEpisodeIDs ?? []
        let watched = duration.isFinite && duration > 0 && seconds / duration >= 0.9
        if watched && !completed.contains(episodeID) { completed.append(episodeID) }
        let yummyID: String?
        if case .yummy(let title) = source { yummyID = String(title.id) } else { yummyID = nil }
        history.save(WatchProgress(releaseID: id, title: presentation.title,
                                   poster: presentation.posterURL?.absoluteString,
                                   episodeID: episodeID, episodeNumber: episode.number,
                                   position: seconds, duration: duration.isFinite ? duration : 0,
                                   voice: savedName(option), completedEpisodeIDs: completed, updatedAt: Date(),
                                   source: yummyID == nil ? nil : "YummyAnime", sourceID: yummyID))
        if case .aniLiberty = source, episode.id.hasPrefix("aniliberty:") {
            history.uploadToAniLiberty(episodeID: episodeID, time: seconds, watched: completed.contains(episodeID))
        }
    }

    private func savedName(_ option: PlaybackOption) -> String? { option.historyVoice }

}

struct UnifiedSourceDetailView: View {

    @State private var session: PlaybackSession
    let onBack: () -> Void
    let onRelatedYummy: ((YummyTitle) -> Void)?
    let autoStart: Bool
    var onLibraryPage: ((LibraryPage) -> Void)?
    var onRelatedRelease: ((Release) -> Void)?
    @State private var relatedReleases: [Release] = []
    @State private var relatedError: String?
    @State private var confirmHistoryReset = false

    init(source: CatalogPlaybackSource, autoStart: Bool = false, onRelatedYummy: ((YummyTitle) -> Void)? = nil,
         animeGo: AnimeGoTitle? = nil, yummy: YummyTitle? = nil, liberty: Release? = nil, onLibraryPage: ((LibraryPage) -> Void)? = nil, onRelatedRelease: ((Release) -> Void)? = nil,
         onBack: @escaping () -> Void) {
        _session = State(initialValue: PlaybackSession(source: source, provider: CatalogPlaybackProvider(animeGo: animeGo, yummy: yummy, liberty: liberty), autoStart: autoStart))
        self.onLibraryPage = onLibraryPage
        self.onRelatedRelease = onRelatedRelease
        self.onRelatedYummy = onRelatedYummy
        self.autoStart = autoStart
        self.onBack = onBack
    }

    var body: some View {
        Group {
            if session.showingPlayer {
                UnifiedPlaybackView(session: session, onLibraryPage: { page in
                    session.closePlayer()
                    if let onLibraryPage { onLibraryPage(page) } else { onBack() }
                }, onClose: closePlayback)
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Button(action: onBack) { Label("Назад", systemImage: "chevron.left") }
                            .buttonStyle(.plain)
                        Spacer()
                        EmptyView()
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 8)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 26) {
                            UniversalTitleHeader(content: session.presentation, bookmark: session.bookmark)
                            HStack {
                                Button { Task { await session.openPreferredEpisode() } } label: { Label("Смотреть", systemImage: "play.fill") }
                                    .buttonStyle(LibrixButtonStyle())
                                    .disabled(session.loading || session.episodes.isEmpty)
                                Text("Просмотрено \(session.completedEpisodeIDs.count) из \(session.episodes.count)").foregroundStyle(.secondary)
                            }
                            RelatedReleaseCards(shikimoriID: session.shikimoriID,
                                                releases: onRelatedRelease == nil ? [] : relatedReleases,
                                                onRelatedRelease: onRelatedRelease, onOpen: onRelatedYummy)
                            if let relatedError { Text(relatedError).font(.caption).foregroundStyle(.secondary) }
                            if session.loading && session.episodes.isEmpty {
                                ProgressView("Загрузка серий…")
                            } else if let error = session.error, session.episodes.isEmpty {
                                ContentUnavailableView("Не удалось загрузить серии",
                                                       systemImage: "exclamationmark.triangle",
                                                       description: Text(session.playbackErrorSummary ?? error))
                                Button("Повторить") { Task { await session.load() } }
                            } else {
                                UnifiedEpisodeList(episodes: session.episodes,
                                                   selectedID: session.selectedEpisode?.id,
                                                   completedIDs: session.completedEpisodeIDs,
                                                   episodeProgress: session.episodeProgress,
                                                   onResetHistory: { confirmHistoryReset = true },
                                                   canResetHistory: session.titleProgress != nil && !session.loading) { episode in
                                    Task { await session.open(episode) }
                                }
                            }
                        }
                        .padding(28)
                        .frame(maxWidth: 1200, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .background(SmotriTheme.background)
        .confirmationDialog("Сбросить историю просмотра этого тайтла?", isPresented: $confirmHistoryReset, titleVisibility: .visible) {
            Button("Сбросить историю", role: .destructive) { session.resetTitleHistory() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Отметки и позиции всех серий этого тайтла в Smotri будут удалены. Озвучка, избранное и история на сервере не изменятся.")
        }
        .background(EscapeKeyHandler(action: goBack))
        .background(BackSwipeHandler(enabled: true, action: goBack))
        .task {
            guard case .aniLiberty(let release) = session.source, onRelatedRelease != nil else { return }
            do {
                let franchises: [Franchise] = try await AniAPI.fetch("/anime/franchises/release/\(release.id)")
                var seen: Set<Int> = [release.id]
                relatedReleases = franchises.flatMap { $0.franchiseReleases ?? [] }.map(\.release).filter { seen.insert($0.id).inserted }
            } catch {
                guard !Task.isCancelled else { return }
                relatedError = "Не удалось загрузить связанные релизы."
            }
        }
        .task {
            if autoStart {
                await session.startPlaybackFromHistory()
            } else {
                await session.load()
            }
        }
        .task(id: session.showingPlayer) {
            guard !session.showingPlayer else { return }
            await session.loadDescription()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { break }
                session.saveProgress()
            }
        }
        .onDisappear { session.stop() }
    }

    private func goBack() {
        if let window = NSApplication.shared.keyWindow, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        } else if session.showingPlayer {
            closePlayback()
        } else {
            onBack()
        }
    }

    private func closePlayback() {
        let returnToOrigin = autoStart && session.episodes.isEmpty
        session.closePlayer()
        if returnToOrigin { onBack() }
    }
}

private struct RelatedReleaseCards: View {
    let shikimoriID: Int?
    let releases: [Release]
    let onRelatedRelease: ((Release) -> Void)?
    let onOpen: ((YummyTitle) -> Void)?
    @State private var items: [ShikimoriRelated.Anime] = []
    @State private var loadingID: Int?
    @State private var error: String?
    @State private var openTask: Task<Void, Never>?

    private var fallbackSeasons: [ShikimoriRelated.Anime] {
        unrepresentedRelatedSeasons(items, releases: releases, currentID: shikimoriID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !releases.isEmpty || !fallbackSeasons.isEmpty {
                Text("Связанные релизы").font(.headline)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(releases) { item in
                            Button { onRelatedRelease?(item) } label: {
                                card(title: item.name.main, poster: item.posterURL, loading: false)
                            }.buttonStyle(.plain)
                        }
                        ForEach(fallbackSeasons, id: \.id) { item in
                            Button {
                                openTask = Task { await open(item) }
                            } label: {
                                card(title: item.title, poster: item.posterURL, loading: loadingID == item.id)
                            }
                            .buttonStyle(.plain)
                            .disabled(loadingID != nil)
                        }
                    }
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: shikimoriID) {
            items = []
            error = nil
            guard let shikimoriID, onOpen != nil else { return }
            do {
                let result = try await ShikimoriClient.seasons(for: shikimoriID)
                guard !Task.isCancelled else { return }
                items = result
            } catch {
                guard !Task.isCancelled else { return }
                self.error = "Не удалось загрузить связанные сезоны."
            }
        }
        .onDisappear { openTask?.cancel() }
    }

    private func card(title: String, poster: URL?, loading: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AsyncImage(url: poster) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(.white.opacity(0.08))
                    .overlay { Image(systemName: "film").foregroundStyle(.secondary) }
            }
            .frame(width: 100, height: 145).clipped()
            .overlay { if loading { ProgressView().controlSize(.small) } }
            Text(title).font(.caption).lineLimit(2)
                .frame(width: 100, alignment: .leading)
        }
        .help(title)
    }

    private func open(_ item: ShikimoriRelated.Anime) async {
        loadingID = item.id
        defer { loadingID = nil }
        do {
            let titles = try await YummyAnime.shared.titles(shikimoriID: item.id)
            guard !Task.isCancelled else { return }
            guard let title = titles.first(where: { $0.remoteIDs?.shikimoriID == item.id }) else {
                error = "Этот сезон не найден в YummyAnime."
                return
            }
            error = nil
            onOpen?(title)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "Не удалось открыть сезон в YummyAnime."
        }
    }
}

private struct UnifiedPlaybackView: View {
    let session: PlaybackSession
    var onLibraryPage: ((LibraryPage) -> Void)? = nil
    let onClose: () -> Void
    var body: some View {
        UnifiedPlayerScreen(player: session.player, loading: session.loading, error: session.playbackDiagnosticReport,
                            opening: session.selectedSkipMarkers.opening,
                            ending: session.selectedSkipMarkers.ending,
                            skipTimingsVerified: session.selectedSkipMarkersVerified,
                            episodes: session.episodes, selectedEpisodeID: session.selectedEpisode?.id,
                            completedEpisodeIDs: session.completedEpisodeIDs, episodeProgress: session.episodeProgress,
                            title: session.presentation.title,
                            posterURL: session.presentation.posterURL,
                            notice: session.playbackNotice,
                            errorSummary: session.playbackErrorSummary,
                            onRetry: { Task { await session.retryUnavailable() } },
                            onLibraryPage: onLibraryPage,
                            onEpisode: { episode in Task { await session.open(episode) } },
                            onBack: onClose) {
            Menu {
                Picker("Озвучка", selection: Binding(
                    get: { session.selectedOption?.voiceKey ?? "" },
                    set: { key in
                        guard key != session.selectedOption?.voiceKey,
                              let group = session.voiceGroups.first(where: { $0.id == key }),
                              let option = session.preferredOption(for: group) else { return }
                        Task { await session.select(option) }
                    }
                )) {
                    if session.selectedOption == nil {
                        Text("Озвучка не выбрана").tag("").disabled(true)
                    }
                    ForEach(session.visibleVoiceGroups.filter { session.preferredOption(for: $0) != nil }) { group in
                        Text(group.name).tag(group.id)
                    }
                }
                .pickerStyle(.inline)
                .disabled(session.loading)
                if session.showUnavailableVoices {
                    ForEach(session.visibleVoiceGroups.filter { session.preferredOption(for: $0) == nil }) { group in
                        let variant = group.variants.first
                        let host = variant?.webReference?.embedURL?.host
                        let player = variant?.playerName ?? "нет плеера"
                        let detail = session.voiceFailureDetail(for: group)
                            ?? [player, host].compactMap { $0 }.joined(separator: " · ")
                        if group.variants.contains(where: \.isNative) {
                            Button {
                                Task { await session.retryUnavailable(voiceKey: group.id) }
                            } label: {
                                Label(group.name + " — недоступна, повторить", systemImage: "arrow.clockwise")
                                    .help(detail)
                            }.disabled(session.loading)
                        } else {
                            Label(group.name + " — недоступна (" + detail + ")", systemImage: "exclamationmark.triangle")
                        }
                    }
                }
                if session.unavailableVoiceCount > 0 {
                    Divider()
                    Button(session.showUnavailableVoices
                           ? "Скрыть недоступные"
                           : "Показать недоступные (\(session.unavailableVoiceCount))") {
                        session.showUnavailableVoices.toggle()
                    }
                }
                Divider()
                Button("Обновить список озвучек") { Task { await session.retryUnavailable() } }
                    .disabled(session.loading)
                Button("Скопировать полную диагностику") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.completeDiagnosticReport, forType: .string)
                }
            } label: {
                Image(systemName: "waveform").font(.system(size: 20)).help(session.selectedOption?.studio ?? "Озвучка")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            Menu {
                // The second menu selects the actual provider/quality without
                // expanding the main voice menu into a flat list of duplicates.
                let groups = session.selectedVoiceGroup.map { [$0] } ?? session.visibleVoiceGroups
                ForEach(groups) { group in
                    Section(group.name) {
                        ForEach(group.sourceMenuOptions(failedIDs: session.failedOptionIDs,
                                                        verifiedIDs: session.verifiedOptionIDs).filter {
                            $0.isNative && (session.showUnavailableVoices || !session.failedOptionIDs.contains($0.id))
                        }) { option in
                    Button {
                        Task { await session.select(option) }
                    } label: {
                        let status = session.failedOptionIDs.contains(option.id) ? " — недоступно" : session.verifiedOptionIDs.contains(option.id) ? " — проверено" : ""
                        let capability = option.qualityLabel
                        let name = option.providerID.rawValue + " · " + option.playerName + " · " + capability + status
                        if session.selectedOption?.id == option.id { Label(name, systemImage: "checkmark") }
                        else { Text(name) }
                    }
                    .disabled(session.loading || session.failedOptionIDs.contains(option.id))
                        }
                    }
                }
            } label: {
                Text(session.selectedOption?.quality.map { $0 >= 720 ? "HD" : "SD" } ?? "AUTO")
                    .font(.system(size: 11, weight: .black))
                    .padding(.horizontal, 3).padding(.vertical, 2)
                    .overlay { RoundedRectangle(cornerRadius: 2).stroke(.white, lineWidth: 1.5) }
                    .help(session.selectedOption?.qualityLabel ?? "Авто")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(session.voiceGroups.isEmpty || session.loading)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                await session.recoverFailedItem()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { notification in
            if let item = notification.object as? AVPlayerItem, item === session.player.currentItem {
                Task { await session.recoverFailedItem(force: true) }
            }
        }
    }
}


/// Include discovery even when playback never obtained a native option.
func makePlaybackDiagnosticReport(error: String, discovery: [String], providers: String,
                                  optionCount: Int) -> String {
    let details = [
        "Нативных вариантов: \(optionCount)",
        "Источники: " + (providers.isEmpty ? "нет" : providers),
        "Маршрут AVPlayer: системный"
    ] + discovery
    var seen = Set<String>()
    return (error.components(separatedBy: "\n") + details)
        .filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "\n")
}
