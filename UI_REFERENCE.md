# AniLibrix UI reference mapping

Reference revision: pavloniym/anilibrix@dfb96174ba2efc6b68ba51bcdba4637750be345e (MIT). Native SwiftUI/AVPlayer implementation; no Vue or Electron runtime.

| Original component | Native equivalent | Reference metrics |
|---|---|---|
| layouts/base/BaseLayout.vue | AniLibertyView | 5% side inset, 15 top, 30 bottom |
| components/app/toolbar/AppToolBar.vue | LibraryNavigationBar + shared toolbar | navigation, search and account on same line |
| views/releases/components/slider/components/poster/SliderPoster.vue | FeaturedReleaseView | 14.5vw × 34.5vh, min 175×250, inactive opacity 0.75 |
| views/releases/components/slider/components/control/SliderControl.vue | FeaturedReleaseView | arrows outside carousel ±43 |
| views/releases/components/actions/ReleasesActions.vue | FeaturedReleaseView | Смотреть / Релиз |
| components/release/card/ReleaseCard.vue | UniversalTitleHeader | circular 220 avatar |
| views/catalog/components/release/CatalogRelease.vue | CatalogTitleRow | portrait 160×240, transparent row |
| components/release/episodes/ReleaseEpisodes.vue | UnifiedEpisodeList | search, sort, dense dividers |
| components/video/interface/PlayerInterface.vue | UnifiedPlayerScreen | bottom 32, headline/time, timeline, 3 control groups, 2.5 sec hide |
| components/video/interface/components/play/PlayerPlay.vue | UnifiedPlayerScreen | 90×90 play, 40 icon |

The comparison is based on the original renderer source, not a live pixel diff. Native menu appearance, font, system titlebar, unsupported features and provider-specific metadata differ. Test command: xcodebuild -project Smotri.xcodeproj -scheme Smotri -destination 'platform=macOS' test.

## Favorites and episode titles

- FavoritesView.vue / FavoritesToolbar.vue / FavoritesFlowView.vue / FavoritesRelease.vue: local favorites use a title/subtitle, 48-point search/reload/settings controls, 4-column grid (6 at viewport width >= 1264), 0.7 poster aspect ratio and a hover reveal. "Все" is a default view filter, never a stored category or remote list. Category tabs and context menus are Smotri-specific extensions. Original year grouping, full-release progress bars and description reveal require additional metadata and are not simulated.
- ReleaseFavorite.vue: compact star button retains the native category menu.
- ReleasesSlider.vue: navigation arrows are siblings of the scrolling posters, rather than overlaying the viewport.
- Episode names are no longer decoded from streaming sources or stored in CatalogEpisode; all episode labels derive from the number (including fractional specials). Native macOS build/UI verification remains pending.

## Screenshot-based correction (4 December 2026)

- Removed the older-release pagination control and its state/request from the Releases view; latest feed remains separate from catalogue search.
- Carousel has an explicit height and leading scroll position, keeps selected poster visible, and uses the full 90% content width. Reduced vertical gaps, darkened search, matched uppercase navigation/actions and description line spacing.
- Latest release chip uses the API's latest_episode.ordinal, with fallback to loaded episode list; genres come from release metadata.
- Added explicit SmotriTests -> Smotri dependency to project.xcproj after xcodebuild reported both targets with no dependencies and could not resolve the Smotri module. Xcode verification still required.

## Player parity and CI

- Custom Vuetify-style track (2-point bar, circular thumb, time tooltip) replaces Aqua sliders; volume track 70 points, stepped by 0.1. Speed list matches original 2x through 0.5x including 1.75x.
- 400-point temporary episodes drawer, modal backdrop, 90-point center play control, 48-point action buttons, release/favorites/episode navigation, playback feedback (70 points / 600 ms), 10-second keyboard seeks and F fullscreen. Native PiP is shown when supported by AVKit and enabled when possible.
- macOS tests workflow runs on xcode-27 with Xcode 27.2, stores result bundle and log. CI overrides minimum OS to 27.0 only to support the hosted image. Layout and timeline regression tests added; actual pixel comparison and live video playback remain separate from unit tests.

## Catalog, search and navigation

- Toolbar autocomplete is independent of the catalog/release feed; minimum three characters, one-second debounce, poster/title/subtitle rows and direct release navigation. All three existing search providers remain supported.
- Catalog uses paginated AniLiberty catalog API, genre/year filters, freshness/rating sorting, refresh/filter toolbar, 160×240 posters and release metadata. External titles remain discoverable in global search.
- Back gesture is scoped to detail/player and non-release pages with navigation history; precise horizontal swipes over horizontal scroll views are ignored. Active carousel selection is retained when returning.
- Playback options use canonical studio labels, per-episode failed variant tracking, automatic fallback and manual retry. Real provider availability and gesture feel require device/runtime validation.

- Catalog state persists across detail navigation; autocomplete results are rendered at the root overlay for reliable selection. Initial native stream verification now also checks advancing playback; retry refreshes provider data and stream links, and runtime failure-to-end notifications trigger fallback.

- Retry bypasses cached AniLiberty detail responses, uses refreshed metadata for cross-provider matching, retains playback position, and reports sanitized per-variant error domain/code without temporary stream URLs. Exact localized title and year provide a conservative alternate AnimeGo match. Added deterministic stale-link refresh regression test.

## Search relevance and source discovery

- Global autocomplete ranks all three providers by normalized exact title/alias, prefix, substring, word coverage and edit-distance similarity, with native provider priority only as a tie-breaker. Provider labels are shown and individual results remain selectable. Fuzzy search scores never authorize playback merges.
- Quick AniLiberty search falls back to documented catalog metadata search if no exact match is found. Confirmed hints, exact title/year and alias/year matching help identify correct releases; AnimeGo and YummyAnime can match directly without an AniLiberty intermediary. Ambiguous matches remain unmerged.
- CVH distinguishes missing token, ambiguous/missing episode-studio, unavailable video, missing HLS and unsupported stream host; canonical studio aliases are used only when an exact match is absent and the candidate is unique. No new stream hosts or access bypasses are introduced.
- Public AniLiberty web page lists the 2022 release of Восхождение в тени, but real API/video access was not confirmed in the editing environment.

- CI also performs a non-blocking public metadata smoke check for the 2022 regression title Восхождение в тени, records search/detail response status and counts of HTTPS stream fields, and never logs media URLs or tokens. This check is not a real playback test. Search scores are precomputed once per result before sorting.

- Dedicated, non-blocking macOS CI live smoke test uses the actual Swift metadata decoder and native AVPlayer startup for episode 1 of release 9265; muted playback is stopped immediately after startup. It tries normal provider quality variants and reports sanitized stage/error codes. The test is skipped by default, enabled only in the separate CI step, and does not treat network-dependent failures as deterministic build failures.

- Search results now group mutually unambiguous cross-provider duplicates. The representative is the best title match, with provider priority only on ties; known conflicting IDs/years and ambiguous remakes remain separate. Exact names with missing metadata may be grouped for display only, not for stream merging. The search row lists all grouped providers. AniLiberty quick search tries sentence-case/terminal-punctuation variants before catalog fallback; live regression now uses the lowercase query from the screenshot.

- Grouped search navigation uses native AniLiberty when a native member exists; title ranking remains unchanged. When starting from YummyAnime, exact alias plus title can confirm identity if a year is missing, never if known IDs or years conflict. Documented release-by-alias fallback uses only a safe slug and validates returned identity. Search failures and native source discovery failures are visible with sanitized codes. The live smoke test now enters a real PlaybackSession from synthetic external metadata and simulates primary provider failure; native discovery and playback use real public API/AVPlayer. Actual authenticated YummyAnime/CVH is not tested.

- Native release loading now uses one fresh detail request for both primary and secondary sources, validates returned release ID, and respects the provider's explicit `is_blocked_by_geo` / `is_blocked_by_copyrights` flags. A 404 is not interpreted as proof of region blocking and is not concealed by cached streams. Diagnostics include the requested release ID, API path and response MIME type, but no response body or stream URL. Added 404/restriction tests and a live second-season startup check. The user's local network remains outside hosted CI.

- Explicit `Accept: application/json` for public AniLiberty requests; distinguish unexpected HTML from successful JSON and preserve HTTP status and MIME for errors. No alternative host or access workaround. Fixed the old adapter fixture test to inject detail metadata instead of accidentally requesting live release ID 1 after the previous always-refresh change. Added deterministic request-header and HTML/JSON response regression tests.

- Preserve browser-only YummyAnime player metadata (including Kodik when present in the provider's listing) and episodes separately from native AVPlayer candidates; no extraction of streams from unsupported players. Explicit link to the matched provider title page, available on details and in player error/menu; website controls and history remain separate. Use concise error summary and a copyable diagnostic popover. A generic 404 is not a confirmed geographic restriction. Actual authenticated provider playback remains outside CI.

- YummyVideo decoding now accepts the alternate metadata shapes documented by the official YummyAnime Lampa plugin (`yummyanime/yummy-lampa-plugin`, `tests/fixtures/yani-api/videos.json`): nested iframe references, alternate `url` / `player_url`, `data` as object or encoded JSON, translation labels, and numeric episode/index fields. Synthetic fixture regression verifies that these remain browser-only, not fake AVPlayer streams.

## Optional selective Happ metadata route

Settings → Network / Happ: off by default, HTTP loopback 10809 or SOCKS5 loopback 10808, no credentials. Public AniLiberty detail uses system route first and one optional proxy retry for 404 or transient connectivity/server failures. Selected external title discovery may use Happ if no unique direct match exists, with normal strict title identity validation. No global proxy or catalog/autocomplete rerouting; explicit region/copyright flags and 401/403/429/451 are respected. An isolated ephemeral URLSession uses the documented Network ProxyConfiguration API, no cookie/credential storage, and no direct failover within the proxy session. AVPlayer itself continues to use system routing; this is metadata-only and cannot guarantee media segment access. Keep browser fallback until actual local playback is verified. Unit tests cover the routing policy and session configuration; hosted CI cannot connect to the user's local Happ.

- Happ settings now offer an explicit connection probe through the configured loopback proxy to public metadata, not media. Playback diagnostics include route state, counts of search results / exact titles / strictly confirmed identities, initial error and proxy error, native option count and system AVPlayer routing, even if no native option was created. No changes to routing policy or provider identity rules. Added deterministic diagnostic tests.

## Independent Xray helper (experimental)

- Optional loopback HTTP 17809 route, separate from Happ; normal app/system traffic unchanged. The local user runs `brew install xray` and `python3 scripts/smotri-xray.py`, then enters their private HTTPS subscription in a hidden prompt (or `--file` for a local JSON export). The subscription is never stored, sent to CI, placed in command arguments, or written to source. Only named individual VLESS TCP/RAW REALITY profiles are imported, from plain/base64 URI lists or named JSON configs; labels containing white/allow-list markers and opaque auto/unnamed profiles are excluded. Unsupported transports/encrypted subscriptions/redirects are not handled yet. Xray observatory uses leastPing over eligible nodes with a blackhole fallback, no system proxy/TUN and loopback HTTP restricted to public AniLiberty API. Subscription refresh requires a helper restart. Native video still uses system routing. This is a separate manually launched helper, not a bundled or automatically managed Xray binary, and has not been tested with the user's private subscription. CI tests only synthetic parser/config data and Swift route policy.

- Subscription importer now provides an offline-safe `--inspect` mode (no Xray launch), reporting only HTTP status, recognized MIME, format and aggregate accepted/excluded/unsupported counts. Supports named JSON wrappers and mixed URI lists; excludes service quota labels and nested excluded names. Same-origin HTTPS redirects only; no cross-origin redirects, protected subscription decoding, credentials in logs or subscription fixtures. Actual GruVPN response remains unverified.

- TLS subscription import: optional `truststore` on macOS/Python 3.10+ selects native system certificate validation, otherwise Python's normal verified SSL context. No global SSL patch, insecure mode, certificate exceptions, or retry after a rejected certificate. Diagnostics distinguish certificate verification code from generic TLS errors, without raw exception text. Install locally in a separate venv (`python3 -m venv .venv-xray`; `.venv-xray/bin/python -m pip install truststore`; `.venv-xray/bin/python scripts/smotri-xray.py --inspect`). Actual provider certificate has not been verified from the user's network.

- Fixed Xray CLI stdin loader (`stdin:`) and standard/URL-safe Base64 normalization. Added `--check-config`, validation via real `xray run -test`, loopback port preflight and readiness check before announcing startup. Raw subprocess output is kept in a bounded in-memory tail and never printed; known error categories and numeric exit status are reported. CI includes an optional real Xray config-only check with synthetic metadata, not private subscription or actual remote playback.

- CVH metadata matching now accepts a distinct display-label parameter (`dubbing`) in addition to the technical studio code, numeric/string IDs and episode numbers, and repeated identical media IDs. This follows the documented distinction in YummyAnime's Lampa plugin while retaining strict episode and voice identity; no arbitrary first-candidate selection, no new hosts, and explicit region tag 5 is rejected. Existing token requirement remains. Synthetic tests only; actual provider response for the user's failing title has not been captured. Selective Xray route is unchanged.

- Added explicit in-app YummyAnime website fallback in native playback error screen using WKWebView. Opens only the matched HTTPS release page on old.yummyani.me, with isolated nonpersistent web data, no native account tokens, stream extraction, custom proxy, script injection or access-control changes. The website handles its own episode/player selection, playback and restrictions. External browser fallback remains; native history and controls are not synced with the web page. CVH's explicit regional denial is shown before generic AniLiberty missing-release diagnostics. Tests cover URL allowlisting and error precedence. Actual third-party web playback and macOS UI require local verification.

- Independent catalogue discovery: YummyAnime keeps original_title, other_titles and japanese metadata, per the public YummyAnime Lampa API fixtures. Secondary AnimeGo and YummyAnime lookups use up to four distinct catalog names, keep unique provider IDs, surface errors and require a unique exact name + known matching year (or existing external ID rules for AniLiberty). External-to-external matching uses the originally selected title, not AniLiberty as a bridge. Synthetic tests cover differing localized titles, year conflicts, error continuation and deduplication. No new playback provider or proxy rules; actual availability of the example remains unverified.

- Extended opt-in direct-first proxy transport to read-only YummyAnime catalogue/videos, AnimeGo search/player, AniBoom and CVH requests on ordinary network errors and HTTP 404/5xx, with isolated sessions and same-origin redirect restrictions. Explicit provider denials are not retried. Authentication and account writes remain system-routed. Xray helper permits known provider domains; unknown domains are blocked, no unrestricted proxy. The in-app YummyAnime web page has a user-selected isolated WebKit proxy mode, off initially; third-party web/CDN hosts outside the allowlist may fail. AVPlayer media routing is unchanged; no claim of native support for Kodik or Alloha. Restart helper to apply changed domains. Regression tests cover routing allowlist and denial policy; local provider connectivity not verified.

- AnimeGo uses its current canonical animego.me address for search, player API and catalogue page links; both old/new known hosts remain in the read-only request and Xray allowlists. YummyAnime WebKit fallback now uses an isolated persistent profile with ordinary same-origin website navigation and a return-to-title button, explicitly resets proxy settings on direct mode, and reports main-frame HTTP status/host or safe network error code. It does not import cookies, automate sign-in or modify provider restrictions. The 404 may be session-dependent or server-side; actual user session and playback are not verified in CI. Restart Xray for domain changes.

- AnimeGo search HTML parsing now tolerates attribute order, single/double quotes, nested release-year labels, and different grid class ordering. Keeps year unknown when absent, does not infer a year from a slug, and requires exact matching as before. Discovery diagnostics distinguish number of queries, exact-name results, missing years, and known years among exact matches. Synthetic HTML tests only; actual provider markup for a failing user's query has not been verified. No changes to access-denial handling or proxy routing.

- Selected YummyAnime catalogue entries now fetch read-only GET /anime/{id} (documented by the official Lampa plugin detail fixture) before cross-catalogue matching. Decode detail independently of its URL field and merge names/year/ID only after matching numeric catalogue identity and rejecting conflicting year/external IDs. Keep original alias and display title; prefer alternate names before Japanese script in bounded lookups. Detail failure is diagnostic and leaves original source usable. No change to explicit access denials or media resolution. Tests use synthetic detail responses; actual provider response not verified.

- AnimeGo search cards now prefer visible title-container text and the original-name `fw-lighter` class, with existing tooltip/style fallbacks. AnimeGo voice parsing retains advertised provider/translation pairs rather than dropping every non-AniBoom player. Native options remain restricted to the existing supported AniBoom resolver; other voices are separately shown as links to the verified AnimeGo title page in the voice menu and counted in diagnostics. No attempt to extract media from unknown embeds or alter explicit access restrictions. Synthetic regressions cover title markup and AniDUB on a non-native provider; real title availability remains unverified.

## Unified catalogue and playback domain

- `CatalogTitleMetadata` centralizes provider ID, title aliases, external ID, year and presentation; existing provider DTOs stay at the adapter and routing boundaries. Cross-external identity uses the common strict identity check. Existing provider-specific account, favorites and related-title DTOs are retained for compatibility.
- `PlaybackOption` now contains both native and website capabilities in one collection. `ProviderWebReference` retains catalogue, release page, episode, studio and actual upstream player; YummyAnime and AnimeGo use the same model. Removed separate AnimeGo web-voice arrays and computed web labels from the common options. Native automatic retries exclude website capabilities, and explicit web selection opens an isolated provider page inside the app rather than launching a browser. The page still requires the user's ordinary selection of episode/studio; no claim that unsupported embeds can be resolved by AVPlayer. No proxy or access policy changes. Tests cover retained alternatives, grouping and no native retries of web options. Real availability of both reported titles remains unverified.

- Playback adapters now populate explicit typed catalogue, studio, quality and engine fields; compatibility inference is confined to the legacy initializer. CVH resolution moved to the API boundary, so PlaybackSession only accepts resolved native media; website capabilities never enter automatic playback. Search alias ranking is preserved, identity checks use shared metadata with a legacy strict alias fallback, and discovery logs the top three nonmatching public AnimeGo titles to distinguish missing catalogue records from search/parser problems. Fixed Swift Testing macro compilation in the new regression test.
