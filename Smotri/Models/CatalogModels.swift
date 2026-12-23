import Foundation

enum PlaybackLocation: Equatable {
    case direct(URL)
    case embedded(URL)
    case deferred(PlaybackReference)
    case website(ProviderWebReference)
}

/// A catalogue-owned page, not an extracted or fabricated media stream.
/// The episode/voice are retained even when the provider requires its own UI.
struct ProviderWebReference: Equatable, Identifiable {
    let provider: PlaybackProviderID
    let pageURL: URL?
    let episode: Double
    let studio: String
    let player: String
    // Keep the advertised player URL from the API, not a guessed media URL.
    var embedURL: URL? = nil
    var id: String { "\(provider.rawValue)|\(pageURL?.path ?? "")|\(episode)|\(studio)|\(player)" }

    var playablePageURL: URL? {
        guard let pageURL else { return nil }
        switch provider {
        case .yummy: return isYummyProviderPage(pageURL) ? pageURL : nil
        case .animeGo: return isAnimeGoProviderPage(pageURL) ? pageURL : nil
        default: return nil
        }
    }

    var playableEmbedURL: URL? {
        guard provider == .animeGo || provider == .yummy, let embedURL else { return nil }
        if isKnownProviderEmbed(embedURL) { return embedURL }
        // AnimeGO can advertise its own episode-specific iframe, not a catalogue page.
        if provider == .animeGo, isAnimeGoWebsiteOrigin(embedURL),
           embedURL.path.hasPrefix("/cdn-iframe/"), embedURL.path.count > "/cdn-iframe/".count {
            return embedURL
        }
        return nil
    }

    var canOpen: Bool { playableEmbedURL != nil || playablePageURL != nil }
}

/// Only explicitly supported provider-owned web origins; an unfamiliar
/// address remains metadata and can be opened via the verified catalogue page.
/// Do not rewrite hosts, forge headers or extract private video endpoints.
func isKnownProviderEmbed(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https",
          url.user == nil, url.password == nil, url.port == nil || url.port == 443,
          let host = url.host?.lowercased() else { return false }
    // Kodik changed its advertised player origin in March 2026.
    return ["kodik.info", "kodik.biz", "kodik.cc", "kodikplayer.com",
            "video.sibnet.ru", "alloha.yani.tv",
            "aniboom.one", "aniboom.tv"].contains(host)
}

func isAnimeGoProviderPage(_ url: URL) -> Bool {
    isAnimeGoWebsiteOrigin(url) &&
    url.path.range(of: #"^/anime/[^/]+-[0-9]+$"#, options: .regularExpression) != nil
}

func isAnimeGoWebsiteOrigin(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" && url.host?.lowercased() == "animego.me" &&
    url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
}

/// A provider-owned reference, resolved only when the viewer selects it.
struct PlaybackReference: Equatable {
    enum Resolver: Equatable {
        case animeGo
        case kodik
    }

    let resolver: Resolver
    let url: URL
    var catalogPage: URL? = nil
}

/// Display normalization is not a resolver or a host trust decision.
func normalizedPlayerName(_ raw: String) -> String {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: #"(?i)^(?:плеер|player)\s*[:–—-]?\s+"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    switch matchKey(name) {
    case "kodik": return "Kodik"
    case "cvh": return "CVH"
    case "alloha": return "Alloha"
    case "aniboom": return "AniBoom"
    case "sibnet": return "Sibnet"
    default: return name.isEmpty ? "Неизвестный плеер" : name
    }
}

enum PlaybackEngine: Equatable {
    case directMedia
    case cvh
    case aniBoom
    case kodik
    case providerEmbed
    case providerWebsite
}

struct PlaybackOption: Identifiable, Equatable {
    let id: String
    let source: String
    let label: String
    let location: PlaybackLocation
    let providerID: PlaybackProviderID
    let studio: String
    let quality: Int?
    let playerName: String
    var yummyAnimeID: Int?
    var yummyEpisode: Int?
    var remoteEpisode: Int?
    var remoteTranslation: Int?
    var skipMarkers: PlaybackSkipMarkers? = nil

    // The adapter provides structured fields; inference exists only for old
    // fixtures/callers and history-compatible labels.
    init(id: String, source: String, label: String, location: PlaybackLocation,
         upstreamPlayer: String? = nil, provider: PlaybackProviderID? = nil,
         studio: String? = nil, quality: Int? = nil) {
        self.id = id
        self.source = source
        self.label = label
        self.location = location
        let inferred: PlaybackProviderID
        if id.hasPrefix("aniliberty:") || source == "AniLiberty" { inferred = .aniLiberty }
        else if id.hasPrefix("animego:") || source == "AnimeGo" { inferred = .animeGo }
        else if id.hasPrefix("yummy:") || source == "YummyAnime" { inferred = .yummy }
        else { inferred = .other }
        let catalogue = provider ?? inferred
        self.providerID = catalogue
        self.studio = catalogue == .aniLiberty ? "AniLiberty" : dubbingDisplayName(studio ?? label)
        self.quality = quality ?? (catalogue == .aniLiberty && label.hasSuffix("p") ? Int(label.dropLast()) : nil)
        if let upstreamPlayer { self.playerName = normalizedPlayerName(upstreamPlayer) }
        else if case .website(let reference) = location { self.playerName = normalizedPlayerName(reference.player) }
        else {
            switch catalogue {
            case .aniLiberty: self.playerName = "AniLiberty"
            case .animeGo: self.playerName = "AniBoom"
            case .yummy: self.playerName = "CVH"
            case .other: self.playerName = source
            }
        }
    }

    var engine: PlaybackEngine {
        switch location {
        case .direct: return .directMedia
        case .embedded: return .cvh
        case .deferred(let reference): return reference.resolver == .kodik ? .kodik : .aniBoom
        case .website(let reference): return reference.playableEmbedURL == nil ? .providerWebsite : .providerEmbed
        }
    }

    var webReference: ProviderWebReference? {
        if case .website(let value) = location { return value }
        return nil
    }
    var isNative: Bool { webReference == nil }

}

/// Compare studio names conservatively; player names and quality are not studios.
private func cleanedDubbingName(_ label: String) -> String {
    var name = (label.components(separatedBy: " · ").first ?? label)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    name = name.replacingOccurrences(of: #"(?i)^\s*(?:озвучка|озвучивание|студия озвучки|dubbing)\s*[:–—-]?\s+"#, with: "", options: .regularExpression)
    name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    return name.trimmingCharacters(in: .whitespacesAndNewlines)
}

func dubbingDisplayName(_ label: String) -> String {
    let name = cleanedDubbingName(label)
    let key = String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    let aliases: [String: String] = [
        "anilibria": "AniLiberty", "aniliberty": "AniLiberty", "анилибрия": "AniLiberty", "анилиберти": "AniLiberty",
        "anistar": "AniStar", "анистар": "AniStar", "anidub": "AniDUB", "анидаб": "AniDUB",
        "anifilm": "AniFilm", "анифильм": "AniFilm", "animevost": "AnimeVost", "анимевост": "AnimeVost",
        "studio band": "Studio Band", "studioband": "Studio Band", "shiza project": "SHIZA Project",
        "shizaproject": "SHIZA Project", "shiza": "SHIZA Project", "dreamcast": "Dream Cast",
        "субтитры": "Субтитры", "subtitles": "Субтитры"
    ]
    if let canonical = aliases[key] { return canonical }
    return name.isEmpty || ["озвучка", "dubbing", "плеер", "cvh"].contains(key) ? "Неизвестная озвучка" : name
}

func dubbingIdentity(_ label: String) -> String? {
    let name = dubbingDisplayName(label)
    guard name != "Неизвестная озвучка" else { return nil }
    return String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
}

func uniqueDubbingOptions(_ options: [PlaybackOption], excluding labels: [String] = []) -> [PlaybackOption] {
    var known = Set(labels.compactMap(dubbingIdentity))
    return options.filter { option in
        guard let key = dubbingIdentity(option.label) else { return true }
        return known.insert(key).inserted
    }
}

struct PlaybackSegment: Equatable, Sendable {
    let start: Double?
    let stop: Double?
}

/// Provider marks are scoped to a particular advertised video, not a studio.
struct ResolvedNativeMedia: Sendable {
    let url: URL
    let markers: PlaybackSkipMarkers?
    var streamsByQuality: [Int: URL] = [:]
    var alternateVideoURLs: [URL] = []
    var inspectAdaptiveQualities = false
}

struct PlaybackSkipMarkers: Equatable, Decodable, Sendable {
    let opening: PlaybackSegment?
    let ending: PlaybackSegment?

    init(opening: PlaybackSegment?, ending: PlaybackSegment?) {
        self.opening = opening
        self.ending = ending
    }

    private struct Mark: Decodable {
        let time: Double
        let length: Double
        enum CodingKeys: String, CodingKey { case time, length }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            func value(_ key: CodingKeys) -> Double? {
                (try? fields.decode(Double.self, forKey: key))
                    ?? (try? fields.decode(String.self, forKey: key)).flatMap(Double.init)
            }
            guard let start = value(.time), let length = value(.length),
                  start.isFinite, length.isFinite, start >= 0, length > 0,
                  (start + length).isFinite else { throw URLError(.cannotParseResponse) }
            self.time = start
            self.length = length
        }

        var segment: PlaybackSegment { PlaybackSegment(start: time, stop: time + length) }
    }

    enum CodingKeys: String, CodingKey { case opening, ending }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        opening = (try? fields.decode(Mark.self, forKey: .opening))?.segment
        ending = (try? fields.decode(Mark.self, forKey: .ending))?.segment
    }

    var hasMarkers: Bool { opening != nil || ending != nil }
}

/// User-facing episode labels depend only on the canonical episode number.
func episodeDisplayTitle(_ number: Double) -> String {
    "Серия \(number.formatted(.number.locale(Locale(identifier: "ru_RU")).grouping(.never).precision(.fractionLength(0...6))))"
}

struct CatalogEpisode: Identifiable, Equatable {
    let id: String
    let number: Double
    let options: [PlaybackOption]
    var displayTitle: String { episodeDisplayTitle(number) }
    var opening: PlaybackSegment? = nil
    var ending: PlaybackSegment? = nil
    var listedProviders: Set<PlaybackProviderID> = []
    var placeholder = false

    var playbackSites: [PlaybackProviderID] {
        let playable = options.filter { $0.isNative || $0.webReference?.canOpen == true }
        return listedProviders.union(playable.map(\.providerID)).filter { $0 != .other }
            .sorted { $0.priority < $1.priority }
    }

    // Both capabilities are represented by the same options array.
    var webPlayerLabels: [String] {
        Array(Set(options.compactMap { $0.webReference == nil ? nil : $0.label })).sorted()
    }
}

/// Merge only episodes from titles already established to be the same release.
func mergeCatalogEpisodes(primary: [CatalogEpisode], additional: [CatalogEpisode]) -> [CatalogEpisode] {
    var result = primary
    for episode in additional {
        if let index = result.firstIndex(where: { $0.number == episode.number }) {
            let current = result[index]
            var knownIDs = Set(current.options.map(\.id))
            result[index] = CatalogEpisode(id: current.id, number: current.number,
                                           options: current.options + episode.options.filter { knownIDs.insert($0.id).inserted },
                                           opening: current.opening ?? episode.opening, ending: current.ending ?? episode.ending,
                                           listedProviders: current.listedProviders.union(episode.listedProviders),
                                           placeholder: current.placeholder && episode.placeholder)
        } else {
            result.append(episode)
        }
    }
    return result.sorted { $0.number < $1.number }
}

/// Canonical release identity and presentation, independent of provider DTOs.
struct CatalogTitleMetadata {
    let provider: PlaybackProviderID
    let providerID: String
    let title: String
    let originalTitle: String?
    let alternateTitles: [String]
    let alias: String?
    let year: Int?
    let shikimoriID: Int?
    let posterURL: URL?
    let description: String?
    let websiteURL: URL?
    var names: [String] { [title, originalTitle].compactMap { $0 } + alternateTitles }
    var lookupNames: [String] { names + [alias].compactMap { $0 } }

    init(_ value: Release) {
        provider = .aniLiberty; providerID = String(value.id)
        title = value.name.main; originalTitle = value.name.english
        alternateTitles = []; alias = value.alias; year = value.year; shikimoriID = value.shikimori?.id
        posterURL = value.posterURL; description = value.description; websiteURL = nil
    }
    init(_ value: AnimeGoTitle) {
        provider = .animeGo; providerID = value.path
        title = value.title; originalTitle = value.english
        alternateTitles = []; alias = nil; year = value.year; shikimoriID = nil
        posterURL = value.posterURL; description = nil; websiteURL = value.pageURL
    }
    init(_ value: YummyTitle) {
        provider = .yummy; providerID = String(value.id)
        title = value.title; originalTitle = value.originalTitle
        alternateTitles = (value.otherTitles ?? []) + [value.japanese].compactMap { $0 }
        alias = value.alias
        year = value.year; shikimoriID = value.remoteIDs?.shikimoriID
        posterURL = value.posterURL; description = value.description; websiteURL = value.pageURL
    }

    /// Never join different seasons or conflicting external identities.
    func confirmsIdentity(with other: CatalogTitleMetadata) -> Bool {
        if let year, let otherYear = other.year, year != otherYear { return false }
        if let shikimoriID, let otherID = other.shikimoriID { return shikimoriID == otherID }
        guard let year, year == other.year else { return false }
        return sharedCatalogName(names, other.names)
    }
}

struct TitlePresentation {
    let title: String
    let subtitle: String?
    let year: Int?
    let poster: PosterReference
    var posterURL: URL? { poster.url }
    let description: String?

    init(_ metadata: CatalogTitleMetadata, descriptionOverride: String? = nil) {
        title = metadata.title
        subtitle = metadata.originalTitle
        year = metadata.year
        poster = PosterReference(metadata)
        description = descriptionOverride ?? metadata.description
    }
    init(_ release: Release) { self.init(CatalogTitleMetadata(release)) }
    init(_ title: AnimeGoTitle) { self.init(CatalogTitleMetadata(title)) }
    init(_ title: YummyTitle) { self.init(CatalogTitleMetadata(title)) }
}

struct Release: Decodable, Identifiable {
    struct Name: Decodable {
        let main: String
        let english: String?
    }
    struct Poster: Decodable {
        let src: String?
    }

    struct ExternalID: Decodable { let id: Int? }

    let id: Int
    let shikimori: ExternalID?
    let name: Name
    let year: Int?
    let poster: Poster?
    let description: String?
    let episodes: [Episode]?
    struct Genre: Decodable { let id: Int?; let name: String }
    struct ReleaseType: Decodable { let value: String?; let description: String? }
    var type: ReleaseType? = nil
    var alias: String? = nil
    var isOngoing: Bool? = nil
    var episodesTotal: Int? = nil
    var createdAt: String? = nil
    var freshAt: String? = nil
    var isBlockedByGeo: Bool? = nil
    var isBlockedByCopyrights: Bool? = nil

    var availabilityError: NSError? {
        if isBlockedByCopyrights == true {
            return NSError(domain: "AniLiberty.CopyrightUnavailable", code: 1)
        }
        if isBlockedByGeo == true {
            return NSError(domain: "AniLiberty.RegionUnavailable", code: 1)
        }
        return nil
    }

    struct LatestEpisode: Decodable { let ordinal: Double? }
    var genres: [Genre]? = nil
    var latestEpisode: LatestEpisode? = nil

    enum CodingKeys: String, CodingKey {
        case id, shikimori, name, year, poster, description, episodes, genres, type, alias
        case latestEpisode = "latest_episode"
        case isOngoing = "is_ongoing"
        case episodesTotal = "episodes_total"
        case createdAt = "created_at"
        case freshAt = "fresh_at"
        case isBlockedByGeo = "is_blocked_by_geo"
        case isBlockedByCopyrights = "is_blocked_by_copyrights"
    }

    /// Franchise summaries include the record creation time even before the
    /// first episode. Sparse search results without these fields are inconclusive.
    var isAnnouncement: Bool {
        if let episodes, episodes.count == 1, let first = episodes.first, first.ordinal == 1 {
            return first.streams.isEmpty && availabilityError == nil && freshAt == nil
        }
        guard (latestEpisodeNumber ?? 0) <= 0, freshAt == nil else { return false }
        if let year, year > Calendar.current.component(.year, from: Date()) { return true }
        return createdAt != nil && isOngoing == false && (episodesTotal ?? 0) == 0
    }

    var genreNames: [String] { genres?.map(\.name) ?? [] }
    var latestEpisodeNumber: Double? {
        latestEpisode?.ordinal ?? episodes?.map(\.ordinal).max()
    }

    var posterURL: URL? {
        guard let path = poster?.src else { return nil }
        return URL(string: path, relativeTo: URL(string: "https://api.anilibria.app"))?.absoluteURL
    }
}

struct Franchise: Decodable {
    struct Entry: Decodable {
        let release: Release
        var sortOrder: Int? = nil
        enum CodingKeys: String, CodingKey { case release; case sortOrder = "sort_order" }
    }
    let franchiseReleases: [Entry]?

    enum CodingKeys: String, CodingKey {
        case franchiseReleases = "franchise_releases"
    }
}

struct Episode: Decodable, Identifiable {
    struct Segment: Decodable {
        let start: Double?
        let stop: Double?

        var playbackSegment: PlaybackSegment { PlaybackSegment(start: start, stop: stop) }
    }
    let id: String
    let ordinal: Double
    let hls480: String?
    let hls720: String?
    let hls1080: String?
    var opening: Segment? = nil
    var ending: Segment? = nil

    enum CodingKeys: String, CodingKey {
        case id, ordinal, opening, ending
        case hls480 = "hls_480"
        case hls720 = "hls_720"
        case hls1080 = "hls_1080"
    }

    var streams: [(String, URL)] {
        [("1080p", hls1080), ("720p", hls720), ("480p", hls480)]
            .compactMap { quality, address in
                guard let address, let url = URL(string: address), url.scheme?.lowercased() == "https", url.host != nil else { return nil }
                return (quality, url)
            }
    }

    var catalogEpisode: CatalogEpisode {
        CatalogEpisode(id: "aniliberty:\(id)", number: ordinal,
                       options: streams.map { quality, url in
            PlaybackOption(id: "aniliberty:\(id):\(quality)", source: "AniLiberty",
                           label: quality, location: .direct(url), upstreamPlayer: "AniLiberty",
                           provider: .aniLiberty, studio: "AniLiberty", quality: Int(quality.dropLast()))
        }, opening: opening?.playbackSegment, ending: ending?.playbackSegment, placeholder: ordinal == 1 && streams.isEmpty)
    }
}

struct AnimeGoTitle: Identifiable {
    var genres: [String] = []
    var announced = false
    let path: String
    let title: String
    let english: String?
    let year: Int?
    let posterURL: URL?
    var id: String { path }
    var pageURL: URL? { URL(string: path, relativeTo: URL(string: "https://animego.me"))?.absoluteURL }
}

struct FavoritesPage: Decodable {
    struct Meta: Decodable {
        struct Pagination: Decodable {
            let currentPage: Int
            let totalPages: Int
            enum CodingKeys: String, CodingKey {
                case currentPage = "current_page"
                case totalPages = "total_pages"
            }
        }
        let pagination: Pagination
    }
    let data: [Release]
    let meta: Meta
}


// The provider identifies the adapter, not the name of its upstream video host.
enum PlaybackProviderID: String, CaseIterable, Codable {
    case aniLiberty = "AniLiberty"
    case animeGo = "AnimeGo"
    case yummy = "YummyAnime"
    case other = "Другой источник"

    var priority: Int {
        switch self {
        case .aniLiberty: 0
        case .animeGo: 1
        case .yummy: 2
        case .other: 3
        }
    }
}

extension PlaybackOption {
    var qualityLabel: String { quality.map { "\($0)p" } ?? "Авто" }

    var voiceKey: String {
        dubbingIdentity(studio) ?? "\(providerID.rawValue):\(id)"
    }

    // Retain compatibility with persisted history from the previous player.
    var historyVoice: String? {
        switch providerID {
        case .aniLiberty: nil
        case .animeGo: source == "AnimeGo" ? label : source + " · " + label
        case .yummy: "YummyAnime · " + label
        case .other: source + " · " + label
        }
    }
}

struct PlaybackVoiceGroup: Identifiable {
    let id: String
    let name: String
    let variants: [PlaybackOption]

    /// One row per studio. Prefer confirmed native playback, then untested
    /// native playback, then a provider-owned web player, then its catalogue.
    /// No web page is ever passed to the native retry loop.
    func preferredOption(failedIDs: Set<String>, verifiedIDs: Set<String>) -> PlaybackOption? {
        let eligible = variants.filter { option in
            !failedIDs.contains(option.id) && (option.isNative || option.webReference?.canOpen == true)
        }
        let native = eligible.filter(\.isNative)
        return native.first { verifiedIDs.contains($0.id) } ?? native.first
            ?? eligible.first { $0.engine == .providerEmbed }
            ?? eligible.first { $0.engine == .providerWebsite }
    }

    /// Keep all actual variants, but don't repeat the same catalogue/player/
    /// engine/quality in the menu. A successful variant wins within a bucket.
    /// Alternatives remain in variants for the native retry policy.
    func sourceMenuOptions(failedIDs: Set<String>, verifiedIDs: Set<String>) -> [PlaybackOption] {
        var order: [String] = []
        var chosen: [String: PlaybackOption] = [:]
        func rank(_ option: PlaybackOption) -> Int {
            if verifiedIDs.contains(option.id) { return 0 }
            if failedIDs.contains(option.id) || (!option.isNative && option.webReference?.canOpen != true) { return 2 }
            return 1
        }
        for option in variants {
            let key = "\(option.providerID.rawValue)|\(matchKey(option.playerName))|\(option.engine)|\(option.quality ?? 0)"
            if let current = chosen[key] {
                if rank(option) < rank(current) { chosen[key] = option }
            } else {
                order.append(key)
                chosen[key] = option
            }
        }
        return order.compactMap { chosen[$0] }
    }
}

func nativePlayerMenuGroups(for groups: [PlaybackVoiceGroup], selected: PlaybackVoiceGroup,
                            failedIDs: Set<String>, verifiedIDs: Set<String>) -> [PlaybackVoiceGroup] {
    func nativeOptions(_ group: PlaybackVoiceGroup) -> [PlaybackOption] {
        group.sourceMenuOptions(failedIDs: failedIDs, verifiedIDs: verifiedIDs).filter(\.isNative)
    }
    func playerKey(_ option: PlaybackOption) -> String {
        option.providerID.rawValue + "|" + matchKey(option.playerName)
    }
    let current = nativeOptions(selected)
    var listed = Set(current.filter { !failedIDs.contains($0.id) }.map(playerKey))
    var result = [PlaybackVoiceGroup(id: selected.id, name: selected.name, variants: current)]
    for group in groups where group.id != selected.id {
        let alternatives = nativeOptions(group).filter {
            !failedIDs.contains($0.id) && !listed.contains(playerKey($0))
        }
        if !alternatives.isEmpty {
            result.append(PlaybackVoiceGroup(id: group.id, name: group.name, variants: alternatives))
            listed.formUnion(alternatives.map(playerKey))
        }
    }
    return result
}

func orderedPlaybackOptions(_ options: [PlaybackOption]) -> [PlaybackOption] {
    var ids = Set<String>()
    let unique = options.filter { ids.insert($0.id).inserted }
    var voiceOrder: [String: Int] = [:]
    for (index, option) in unique.enumerated() where voiceOrder[option.voiceKey] == nil {
        voiceOrder[option.voiceKey] = index
    }
    return unique.enumerated().sorted { lhs, rhs in
        let a = lhs.element, b = rhs.element
        if a.providerID.priority != b.providerID.priority { return a.providerID.priority < b.providerID.priority }
        if a.voiceKey != b.voiceKey { return voiceOrder[a.voiceKey, default: 0] < voiceOrder[b.voiceKey, default: 0] }
        if a.quality != b.quality { return (a.quality ?? 0) > (b.quality ?? 0) }
        return lhs.offset < rhs.offset
    }.map(\.element)
}

func playbackVoiceGroups(_ options: [PlaybackOption]) -> [PlaybackVoiceGroup] {
    let ordered = orderedPlaybackOptions(options)
    var keys: [String] = []
    var grouped: [String: [PlaybackOption]] = [:]
    for option in ordered {
        if grouped[option.voiceKey] == nil { keys.append(option.voiceKey) }
        grouped[option.voiceKey, default: []].append(option)
    }
    return keys.compactMap { key in
        guard let variants = grouped[key], let first = variants.first else { return nil }
        return PlaybackVoiceGroup(id: key, name: first.studio, variants: variants)
    }
}


/// Failed variants are scoped to the current episode and never persisted.
func playbackCandidates(preferred: PlaybackOption, options: [PlaybackOption],
                        failedIDs: Set<String>, allowOtherVoices: Bool) -> [PlaybackOption] {
    let ordered = orderedPlaybackOptions(options).filter(\.isNative)
    guard preferred.isNative else { return [] }
    let same = ordered.filter { $0.voiceKey == preferred.voiceKey }
    let rest = allowOtherVoices ? ordered.filter { $0.voiceKey != preferred.voiceKey } : []
    var seen = Set<String>()
    return ([preferred] + same + rest).filter {
        !failedIDs.contains($0.id) && seen.insert($0.id).inserted
    }
}


struct CatalogFilter: Hashable {
    var genres: Set<Int> = []
    var fromYear: Int? = nil
    var toYear: Int? = nil
    var popular = false

    func query(page: Int) -> [URLQueryItem] {
        var items: [URLQueryItem] = [
            .init(name: "page", value: String(page)),
            .init(name: "limit", value: "30"),
            .init(name: "f[sorting]", value: popular ? "RATING_DESC" : "FRESH_AT_DESC")
        ]
        if !genres.isEmpty { items.append(.init(name: "f[genres]", value: genres.sorted().map(String.init).joined(separator: ","))) }
        if let fromYear { items.append(.init(name: "f[years][from_year]", value: String(fromYear))) }
        if let toYear { items.append(.init(name: "f[years][to_year]", value: String(toYear))) }
        return items
    }

    var active: Bool { !genres.isEmpty || fromYear != nil || toYear != nil || popular }
}


extension Release {
    var searchNames: [String] { [name.main, name.english, alias].compactMap { $0 } }
}

extension AnimeGoTitle {
    var searchNames: [String] { [title, english].compactMap { $0 } }
}

extension YummyTitle {
    var searchNames: [String] { catalogTitleNames + [alias] }
    var catalogTitleNames: [String] {
        [title, originalTitle].compactMap { $0 } + (otherTitles ?? []) + [japanese].compactMap { $0 }
    }
}

/// The in-app website fallback may only open a known YummyAnime release page.
func isYummyWebsiteOrigin(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" &&
    url.host?.lowercased() == "old.yummyani.me" &&
    url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
}

func isYummyProviderPage(_ url: URL) -> Bool {
    guard isYummyWebsiteOrigin(url),
          url.path.range(of: #"^/catalog/item/[A-Za-z0-9][A-Za-z0-9_-]{0,249}$"#,
                         options: .regularExpression) != nil else { return false }
    return true
}

/// User-facing summary never asserts a region restriction from a generic 404.
func playbackFailureSummary(error: String, diagnostics: [String]) -> String {
    let details = ([error] + diagnostics).joined(separator: " ")
    if details.contains("CVH.RegionUnavailable") || details.contains("CVH вернул пустой плейлист") {
        return "CVH вернул пустой плейлист и флаг 5. Источник не предоставил видео. Нельзя подтвердить, что причина в вашем регионе. Проверьте доступность этой же озвучки у источника."
    }
    if details.contains("AniLiberty.RegionUnavailable") {
        return "AniLiberty сообщает о недоступности видео в вашем регионе."
    }
    return "Не удалось открыть видео. Возможны ошибка источника, недоступность потока или проблема подключения. Проверьте причины ошибок."
}
