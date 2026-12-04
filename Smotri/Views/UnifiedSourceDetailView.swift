import SwiftUI
import AVKit
import Observation

@MainActor
protocol PlaybackProviding {
    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode]
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption]
    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation
    var discoveryDiagnostics: [String] { get }
    var yummyWebsiteURL: URL? { get }
}

extension PlaybackProviding {
    var discoveryDiagnostics: [String] { [] }
    var yummyWebsiteURL: URL? { nil }
}

/// Resolves provider matches once per title. A failed secondary provider does not
/// prevent the primary catalogue from being displayed.
@MainActor
final class CatalogPlaybackProvider: PlaybackProviding {
    private var failedRoutes: [String: [Int: NSError]] = [:]
    private var generation: UUID?
    private(set) var pinnedNode: Int?
    private let hintedAnimeGo: AnimeGoTitle?
    private let hintedYummy: YummyTitle?
    private let hintedLiberty: Release?
    private var sources: [(source: CatalogPlaybackSource, episodes: [CatalogEpisode])] = []
    private let loadEpisodes: @MainActor (CatalogPlaybackSource) async throws -> [CatalogEpisode]
    private let searchAnimeGo: @MainActor (String) async throws -> [AnimeGoTitle]
    private(set) var discoveryDiagnostics: [String] = []
    private(set) var yummyWebsiteURL: URL?
    private var allowHappDiscovery = true

    init(animeGo: AnimeGoTitle? = nil, yummy: YummyTitle? = nil, liberty: Release? = nil,
         loadEpisodes: (@MainActor (CatalogPlaybackSource) async throws -> [CatalogEpisode])? = nil,
         searchAnimeGo: (@MainActor (String) async throws -> [AnimeGoTitle])? = nil) {
        hintedAnimeGo = animeGo
        hintedYummy = yummy
        hintedLiberty = liberty
        self.loadEpisodes = loadEpisodes ?? { try await CatalogPlaybackAPI.episodes(for: $0) }
        self.searchAnimeGo = searchAnimeGo ?? { try await AnimeGoSearch.search($0) }
    }

    private func recordFailure(_ stage: String, _ error: Error) {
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
        let original = (code.userInfo["HappDirectFailure"] as? String).map { " · исходный запрос: " + $0 } ?? ""
        discoveryDiagnostics.append("\(stage): \(code.domain) (\(code.code))" + detail + response + explanation + original)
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

    private func libertySearch(_ query: String, route: AniRequestRoute = .system) async throws -> [Release] {
        do { return try await AniAPI.searchReleases(query, route: route) }
        catch {
            try Task.checkCancellation()
            if HappMetadataFallback.isExplicitDenial(error) { allowHappDiscovery = false }
            recordFailure(route == .happ ? "AniLiberty / прокси / поиск" : "AniLiberty / поиск", error)
            return []
        }
    }

    private func discoverViaHapp(_ query: String, matching: (Release) -> Bool) async throws -> Release? {
        guard HappProxySettings.enabled else {
            discoveryDiagnostics.append("Прокси: резервный маршрут выключен в настройках")
            return nil
        }
        guard allowHappDiscovery else {
            discoveryDiagnostics.append("Прокси: повторный поиск не выполнялся после явного отказа сервиса")
            return nil
        }
        discoveryDiagnostics.append("Прокси: поиск выбранного релиза через " + HappProxySettings.endpointLabel)
        let candidates = try await libertySearch(query, route: .happ)
        let matched = candidates.filter(matching)
        let exactName = candidates.filter { titleSearchScore(query: query, names: $0.searchNames) == 10000 }.count
        discoveryDiagnostics.append("Прокси: результатов \(candidates.count), точных названий \(exactName), подтверждённых соответствий \(matched.count)")
        guard matched.count == 1, let release = matched.first else { return nil }
        discoveryDiagnostics.append("AniLiberty: соответствие найдено через резервный прокси")
        return release
    }

    func episodes(for requestedSource: CatalogPlaybackSource) async throws -> [CatalogEpisode] {
        sources = []
        discoveryDiagnostics = []
        allowHappDiscovery = true
        discoveryDiagnostics.append(HappProxySettings.enabled ? "Прокси выбран · " + HappProxySettings.endpointLabel : "Прокси: выключен")
        discoveryDiagnostics.append(HappProxySettings.cvhProxyOnly ? "Ссылки CVH: только прокси" : "Ссылки CVH: сначала системное подключение")
        yummyWebsiteURL = nil
        var source = requestedSource
        if case .yummy(let title) = requestedSource {
            yummyWebsiteURL = title.pageURL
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
                recordFailure("Основной источник / серии", error)
            }
        }
        try Task.checkCancellation()
        sources = [(source, primary)]
        if primary.contains(where: { $0.metadataViaHapp }) {
            discoveryDiagnostics.append("AniLiberty: данные релиза получены через резервный прокси")
        }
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
                if liberty == nil, !distinct.contains(where: { matches($0, title) }) {
                    liberty = try await discoverViaHapp(title.title, matching: { matches($0, title) })
                }
            }
        case .yummy(let title):
            if let hintedLiberty, matchesYummy(hintedLiberty, title) { liberty = hintedLiberty }
            else {
                var candidates = try await libertySearch(title.title)
                if candidates.filter({ matchesYummy($0, title) }).isEmpty {
                    try Task.checkCancellation()
                    for name in catalogLookupNames(title.catalogTitleNames).dropFirst() {
                        if !allowHappDiscovery { break }
                        candidates += try await libertySearch(name)
                    }
                    if !candidates.contains(where: { matchesYummy($0, title) }), allowHappDiscovery {
                        candidates += try await libertySearch(title.alias)
                    }
                    if !candidates.contains(where: { matchesYummy($0, title) }), allowHappDiscovery {
                        do {
                            let detail = try await AniAPI.releaseByAlias(title.alias)
                            if matchesYummy(detail, title) { candidates.append(detail) }
                        } catch {
                            try Task.checkCancellation()
                            if HappMetadataFallback.isExplicitDenial(error) { allowHappDiscovery = false }
                            recordFailure("AniLiberty / поиск по alias", error)
                        }
                    }
                }
                var seen = Set<Int>()
                let distinct = candidates.filter { seen.insert($0.id).inserted }
                liberty = uniqueMatch(distinct, where: { matchesYummy($0, title) })
                if liberty == nil, !distinct.contains(where: { matchesYummy($0, title) }) {
                    liberty = try await discoverViaHapp(title.title, matching: { matchesYummy($0, title) })
                }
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
            if case .yummy(let title) = candidate { yummyWebsiteURL = title.pageURL }
            do {
                let episodes = try await loadEpisodes(candidate)
                try Task.checkCancellation()
                sources.append((candidate, episodes))
                if episodes.contains(where: { $0.metadataViaHapp }) {
                    discoveryDiagnostics.append("AniLiberty: данные релиза получены через резервный прокси")
                }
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
        return merged
    }

    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] {
        failedRoutes.removeAll()
        var result = episode.options
        var lastError: Error?
        let candidates = sources.isEmpty ? [(source: source, episodes: [episode])] : sources
        for candidate in candidates {
            guard candidate.source.metadata.provider == .animeGo,
                  let matchedEpisode = candidate.episodes.first(where: { $0.number == episode.number }) else { continue }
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
        if result.isEmpty, let lastError { throw lastError }
        if let extra = try? await CVHPlaybackAPI.additionalVoices(result, episode: episode.number) { result += extra }
        try Task.checkCancellation()
        return orderedPlaybackOptions(result)
    }

    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation {
        guard case .embedded(let reference) = option.location,
              HappProxySettings.cvhProxyOnly, HappProxySettings.usesStandaloneXray else {
            pinnedNode = nil
            return try await CatalogPlaybackAPI.resolve(option)
        }
        let core = ManagedXray.shared
        try await core.ensureReady()
        let token = core.generation
        if generation != token {
            failedRoutes.removeAll()
            pinnedNode = nil
            generation = token
        }
        let query = URLComponents(url: reference, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let key = query.filter { ["anime_id", "episode"].contains($0.name) }.map { $0.value ?? "" }.joined(separator: "/")
        var routes = Array(0..<(core.choice == 0 ? core.nodeCount : 1))
        if let preferred = pinnedNode, let index = routes.firstIndex(of: preferred) {
            routes.swapAt(0, index)
        }
        var last: Error = NativeXrayError.noServers
        for node in routes.prefix(12) {
            try Task.checkCancellation()
            if let failure = failedRoutes[key]?[node] { last = failure; continue }
            let number = core.choice == 0 ? node + 1 : core.choice
            do {
                let location = try await CVHPlaybackAPI.$pinnedNode.withValue(node) {
                    try await CatalogPlaybackAPI.resolve(option)
                }
                guard core.generation == token else { throw NativeXrayError.notReady }
                pinnedNode = node
                discoveryDiagnostics.append("CVH · сервер № \(number): ссылка получена")
                return location
            } catch {
                try Task.checkCancellation()
                guard core.generation == token else { throw NativeXrayError.notReady }
                let failure = error as NSError
                discoveryDiagnostics.append("CVH · сервер № \(number): \(failure.domain) (\(failure.code))")
                guard ["CVH.RegionUnavailable", "CVH.XrayConnection"].contains(failure.domain) ||
                      (failure.domain == "CVH.HTTP" && (500...599).contains(failure.code)) else { throw error }
                failedRoutes[key, default: [:]][node] = failure
                last = failure
            }
        }
        let hint = "CVH: серверы не дали доступ. В настройках сети выберите профиль, который работает в Happ."
        if !discoveryDiagnostics.contains(hint) { discoveryDiagnostics.append(hint) }
        throw last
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

    var episodes: [CatalogEpisode] = []
    var selectedEpisode: CatalogEpisode?
    var options: [PlaybackOption] = []
    var selectedOption: PlaybackOption?
    var webSelection: ProviderWebReference?
    private var relay: MediaRelay?
    private var resumeNativeAfterWeb = false
    var webOptions: [PlaybackOption] { options.filter { !$0.isNative } }
    var nativeOptions: [PlaybackOption] { options.filter(\.isNative) }
    var webLabels: [String] { Array(Set(webOptions.map(\.label))).sorted() }
    // Kept for compatibility with the existing tests; native playback never sets an embed URL.
    var embeddedURL: URL?
    var loading = false
    var error: String?
    var showingPlayer = false
    var voiceGroups: [PlaybackVoiceGroup] { playbackVoiceGroups(nativeOptions) }
    var selectedVoiceGroup: PlaybackVoiceGroup? {
        voiceGroups.first { $0.id == selectedOption?.voiceKey }
    }

    func preferredOption(for group: PlaybackVoiceGroup) -> PlaybackOption? {
        group.preferredOption(failedIDs: failedOptionIDs, verifiedIDs: verifiedOptionIDs)
    }

    func dismissWebPlayer() {
        webSelection = nil
        if resumeNativeAfterWeb && showingPlayer && player.currentItem?.status == .readyToPlay {
            player.play()
        }
        resumeNativeAfterWeb = false
    }

    init(source: CatalogPlaybackSource, provider: (any PlaybackProviding)? = nil,
         history: WatchHistory? = nil,
         prepare: (@MainActor (URL, AVPlayer, Double, Bool) async throws -> Void)? = nil) {
        self.source = source
        self.provider = provider ?? CatalogPlaybackProvider()
        self.history = history ?? WatchHistory.shared
        self.prepare = prepare ?? { url, player, position, autoplay in
            try await DirectPlaybackPreparation.start(url, player: player, position: position, autoplay: autoplay)
        }
    }

    var presentation: TitlePresentation { TitlePresentation(source.metadata) }

    var shikimoriID: Int? { source.metadata.shikimoriID }

    var yummyPageURL: URL? {
        if case .yummy(let title) = source { return title.pageURL }
        return provider.yummyWebsiteURL
    }


    var playbackDiagnosticReport: String? {
        guard let error else { return nil }
        let providers = Set(options.map { $0.providerID.rawValue }).sorted().joined(separator: ", ")
        return makePlaybackDiagnosticReport(error: error, discovery: provider.discoveryDiagnostics,
                                            providers: providers, optionCount: nativeOptions.count,
                                            viaHapp: selectedEpisode?.metadataViaHapp == true)
            + "\nСкрыто веб-вариантов: \(webOptions.count)"
    }

    var playbackErrorSummary: String? {
        guard let error else { return nil }
        return playbackFailureSummary(error: error, diagnostics: provider.discoveryDiagnostics,
                                      webPlayers: [],
                                      hasWebsite: false)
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

    func load() async {
        loading = true
        error = nil
        do {
            let result = try await provider.episodes(for: source)
            guard !Task.isCancelled else { return }
            episodes = result
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }

    func openPreferredEpisode() async {
        let savedNumber = historyID.flatMap { history.progress(for: $0)?.episodeNumber }
        if let episode = episodes.first(where: { $0.number == savedNumber }) ?? episodes.first {
            await open(episode)
        }
    }

    func open(_ episode: CatalogEpisode) async {
        if selectedEpisode?.id == episode.id, player.currentItem?.status == .readyToPlay {
            showingPlayer = true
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
        webSelection = nil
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
            if let option = preferred ?? savedOption ?? nativeOptions.first {
                let position = saved?.episodeNumber == episode.number ? saved?.position ?? 0 : 0
                lastKnownPosition = position
                await tryCandidates(option, position: position, autoplay: true, request: current, allowOtherVoices: true)
            } else {
                error = webOptions.isEmpty ? "Для этой серии нет доступных вариантов воспроизведения." : "Источник предоставил только веб-страницы. Поток для AVPlayer не найден."
            }
        } catch {
            guard requestID == current, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        if requestID == current { loading = false }
    }

    func select(_ option: PlaybackOption) async {
        guard !loading else { return }
        guard option.isNative else { return }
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
            playbackNotice = "Озвучка \(option.studio) недоступна. Продолжаем \(previousOption.studio)."
            error = nil
        }
        loading = false
    }

    func retryUnavailable() async {
        guard !loading, let episode = selectedEpisode else { return }
        let preferred = selectedOption ?? nativeOptions.first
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
        let choice = preferred.flatMap { old in
            nativeOptions.first { $0.id == old.id } ?? nativeOptions.first { $0.voiceKey == old.voiceKey }
        } ?? nativeOptions.first
        if let choice {
            await tryCandidates(choice, position: position, autoplay: autoplay, request: current, allowOtherVoices: true)
        } else {
            error = "Для этой серии нет доступных вариантов воспроизведения."
        }
        guard requestID == current, !Task.isCancelled else { return }
        if error != nil, let previousItem, let previousOption, previousItem.status == .readyToPlay {
            player.replaceCurrentItem(with: previousItem)
            selectedOption = previousOption
            await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            guard requestID == current, !Task.isCancelled else { return }
            if autoplay { player.play() }
            failedOptionIDs.remove(previousOption.id)
            optionFailures[previousOption.id] = nil
            verifiedOptionIDs.insert(previousOption.id)
            playbackNotice = "Проверка новых ссылок не удалась. Продолжаем предыдущий поток."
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

    private func tryCandidates(_ preferred: PlaybackOption, position: Double, autoplay: Bool,
                               request: UUID, allowOtherVoices: Bool) async {
        let candidates = playbackCandidates(preferred: preferred, options: options,
                                            failedIDs: failedOptionIDs, allowOtherVoices: allowOtherVoices)
        for option in candidates {
            guard requestID == request, !Task.isCancelled else { return }
            do {
                let location = try await provider.resolve(option)
                guard requestID == request, !Task.isCancelled else { return }
                let url: URL
                switch location {
                case .direct(let stream): url = stream
                case .embedded, .deferred, .website: throw URLError(.unsupportedURL)
                }
                guard requestID == request, !Task.isCancelled else { return }
                guard url.scheme?.lowercased() == "https", url.host != nil else { throw URLError(.badURL) }
                player.pause()
                embeddedURL = nil
                var nextRelay: MediaRelay?
                if case .embedded = option.location, HappProxySettings.cvhProxyOnly {
                    nextRelay = try MediaRelay(url, node: (provider as? CatalogPlaybackProvider)?.pinnedNode)
                }
                try await prepare(nextRelay?.local ?? url, player, position, autoplay)
                guard requestID == request, !Task.isCancelled else { return }
                relay = nextRelay
                selectedOption = option
                verifiedOptionIDs.insert(option.id)
                failedOptionIDs.remove(option.id)
                optionFailures[option.id] = nil
                error = nil
                if option.providerID == .aniLiberty, selectedEpisode?.metadataViaHapp == true {
                    playbackNotice = "Данные AniLiberty получены через резервный прокси. Видео — системное подключение."
                } else if option.id != preferred.id {
                    playbackNotice = "Выбран доступный вариант: \(option.studio) · \(option.qualityLabel)."
                }
                return
            } catch {
                guard requestID == request, !Task.isCancelled else { return }
                failedOptionIDs.insert(option.id)
                verifiedOptionIDs.remove(option.id)
                optionFailures[option.id] = Self.failureCode(error)
            }
        }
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
        if let known = error as? NativeXrayError { return known.localizedDescription }
        if failure.domain == "CVH.RegionUnavailable" { return "CVH ограничил доступ в этом регионе (5)" }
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
        webSelection = nil
        resumeNativeAfterWeb = false
        relay = nil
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
        let episodeID: String
        switch source {
        case .aniLiberty:
            episodeID = episode.id.hasPrefix("aniliberty:") ? String(episode.id.dropFirst("aniliberty:".count)) : episode.id
        case .animeGo:
            episodeID = episode.number.formatted(.number.locale(Locale(identifier: "en_US_POSIX")))
        case .yummy:
            episodeID = episode.id
        }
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
            history.uploadToAniLiberty(episodeID: episodeID, time: seconds, watched: watched)
        }
    }

    private func savedName(_ option: PlaybackOption) -> String? { option.historyVoice }

}

private final class MediaRelay {
    let local: URL
    init(_ upstream: URL, node: Int?) throws {
        let port = HappProxySettings.localPort(socks: HappProxySettings.usesSOCKS, standalone: HappProxySettings.usesStandaloneXray)
        guard let address = SmotriMediaOpen(upstream.absoluteString, Int32(port), Int32(node ?? -1)) else {
            throw NSError(domain: "CVH.LocalRelay", code: 1)
        }
        defer { free(address) }
        local = URL(string: String(cString: address))!
    }
    deinit { SmotriMediaClose(local.absoluteString) }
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

    init(source: CatalogPlaybackSource, autoStart: Bool = false, onRelatedYummy: ((YummyTitle) -> Void)? = nil,
         animeGo: AnimeGoTitle? = nil, yummy: YummyTitle? = nil, liberty: Release? = nil, onLibraryPage: ((LibraryPage) -> Void)? = nil, onRelatedRelease: ((Release) -> Void)? = nil,
         onBack: @escaping () -> Void) {
        _session = State(initialValue: PlaybackSession(source: source, provider: CatalogPlaybackProvider(animeGo: animeGo, yummy: yummy, liberty: liberty)))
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
                })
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
                                Text("\(session.episodes.count) эпизодов").foregroundStyle(.secondary)
                                if let url = session.yummyPageURL {
                                    Link(destination: url) { Label("YummyAnime в браузере", systemImage: "safari") }
                                        .buttonStyle(LibrixButtonStyle())
                                }
                            }
                            if let onRelatedRelease, !relatedReleases.isEmpty {
                                Text("Связанные релизы").font(.headline)
                                ScrollView(.horizontal) {
                                    HStack(alignment: .top, spacing: 12) {
                                        ForEach(relatedReleases) { item in
                                            Button { onRelatedRelease(item) } label: {
                                                VStack(alignment: .leading) {
                                                    AsyncImage(url: item.posterURL) { image in image.resizable().scaledToFill() } placeholder: { Rectangle().fill(.white.opacity(0.08)) }
                                                        .frame(width: 100, height: 145).clipped()
                                                    Text(item.name.main).font(.caption).lineLimit(2).frame(width: 100, alignment: .leading)
                                                }
                                            }.buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            if let relatedError { Text(relatedError).font(.caption).foregroundStyle(.secondary) }
                            if let id = session.shikimoriID, let onRelatedYummy {
                                RelatedYummyTitles(shikimoriID: id, onOpen: onRelatedYummy)
                            }
                            if session.loading && session.episodes.isEmpty {
                                ProgressView("Загрузка серий…")
                            } else if let error = session.error, session.episodes.isEmpty {
                                ContentUnavailableView("Не удалось загрузить серии",
                                                       systemImage: "exclamationmark.triangle",
                                                       description: Text(error))
                                Button("Повторить") { Task { await session.load() } }
                            } else {
                                UnifiedEpisodeList(episodes: session.episodes,
                                                   selectedID: session.selectedEpisode?.id) { episode in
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
            await session.load()
            if autoStart && !Task.isCancelled { await session.openPreferredEpisode() }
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
            session.closePlayer()
        } else {
            onBack()
        }
    }
}

private struct RelatedYummyTitles: View {
    let shikimoriID: Int
    let onOpen: (YummyTitle) -> Void
    @State private var items: [ShikimoriRelated.Anime] = []
    @State private var loadingID: Int?
    @State private var error: String?
    @State private var openTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !items.isEmpty {
                Text("Связанные сезоны").font(.headline)
                ForEach(items, id: \.id) { item in
                    Button {
                        openTask = Task { await open(item) }
                    } label: {
                        HStack {
                            Text(item.russian?.isEmpty == false ? item.russian ?? item.name : item.name)
                            if loadingID == item.id { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(loadingID != nil)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
        }
        .task(id: shikimoriID) {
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
            onOpen(title)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "Не удалось открыть сезон в YummyAnime."
        }
    }
}

private struct UnifiedPlaybackView: View {
    let session: PlaybackSession
    var onLibraryPage: ((LibraryPage) -> Void)? = nil

    var body: some View {
        UnifiedPlayerScreen(player: session.player, loading: session.loading, error: session.playbackDiagnosticReport,
                            opening: session.selectedOption?.providerID == .aniLiberty ? session.selectedEpisode?.opening : nil,
                            ending: session.selectedOption?.providerID == .aniLiberty ? session.selectedEpisode?.ending : nil,
                            episodes: session.episodes, selectedEpisodeID: session.selectedEpisode?.id,
                            title: session.presentation.title,
                            posterURL: session.presentation.posterURL,
                            notice: session.playbackNotice,
                            errorSummary: session.playbackErrorSummary,
                            websiteURL: nil,
                            webPlayerLabels: [],
                            onRetry: { Task { await session.retryUnavailable() } },
                            onLibraryPage: onLibraryPage,
                            onEpisode: { episode in Task { await session.open(episode) } },
                            onBack: { session.closePlayer() }) {
            Menu {
                ForEach(session.voiceGroups) { group in
                    if let preferred = session.preferredOption(for: group) {
                        Button {
                            Task { await session.select(preferred) }
                        } label: {
                            if session.selectedOption?.voiceKey == group.id {
                                Label(group.name, systemImage: "checkmark")
                            } else {
                                Text(group.name)
                            }
                        }.disabled(session.loading)
                    } else {
                        Label(group.name + " — недоступна", systemImage: "exclamationmark.triangle")
                    }
                }
                if !session.failedOptionIDs.isEmpty {
                    Divider()
                    Button("Повторить проверку") { Task { await session.retryUnavailable() } }
                        .disabled(session.loading)
                }
            } label: {
                Image(systemName: "waveform").font(.system(size: 20)).help(session.selectedOption?.studio ?? "Озвучка")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(session.nativeOptions.isEmpty)
            Menu {
                // The second menu selects the actual provider/quality without
                // expanding the main voice menu into a flat list of duplicates.
                let groups = session.selectedVoiceGroup.map { [$0] } ?? session.voiceGroups
                ForEach(groups) { group in
                    Section(group.name) {
                        ForEach(group.sourceMenuOptions(failedIDs: session.failedOptionIDs,
                                                        verifiedIDs: session.verifiedOptionIDs)) { option in
                    Button {
                        Task { await session.select(option) }
                    } label: {
                        let status = session.failedOptionIDs.contains(option.id) ? " — недоступно" : session.verifiedOptionIDs.contains(option.id) ? " — проверено" : ""
                        let capability = option.isNative ? option.qualityLabel : (option.engine == .providerEmbed ? "Плеер" : "Страница")
                        let name = option.providerID.rawValue + " · " + option.playerName + " · " + capability + status
                        if session.selectedOption?.id == option.id { Label(name, systemImage: "checkmark") }
                        else { Text(name) }
                    }
                    .disabled(session.loading || session.failedOptionIDs.contains(option.id) || (!option.isNative && option.webReference?.canOpen != true))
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
            .disabled(session.nativeOptions.isEmpty || session.loading)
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
                                  optionCount: Int, viaHapp: Bool) -> String {
    let details = [
        "Нативных вариантов: \(optionCount)",
        "Источники: " + (providers.isEmpty ? "нет" : providers),
        "Метаданные серии через резервный прокси: " + (viaHapp ? "да" : "нет"),
        HappProxySettings.cvhProxyOnly ? "Маршрут AVPlayer для CVH: локальный прокси; остальные источники: системный" : "Маршрут AVPlayer: системный"
    ] + discovery
    var seen = Set<String>()
    return (error.components(separatedBy: "\n") + details)
        .filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "\n")
}
