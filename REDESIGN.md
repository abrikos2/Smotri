# Smotri — AniLibrix-inspired native redesign

Reference: https://github.com/pavloniym/anilibrix (MIT). The implementation is original SwiftUI; no Electron runtime or third-party UI code is copied.

- Dark neutral background and red accent, icon navigation, persistent library search, centred selection in releases carousel with previous/next actions and separate play/details actions, portrait posters and episode list.
- Native AVPlayerLayer video screen with unified timeline, play/pause, volume, speed, fullscreen, previous/next episode and studio/quality/provider menus. Overlay hides after 2.5 seconds of playback inactivity.
- All three routes use PlaybackSession and CatalogPlaybackProvider. Catalogue matching is conservative; external sources merge only through an unambiguous AniLiberty match. Secondary API failures do not remove primary episodes. Duplicate studios are grouped; variants remain selectable (AniLiberty, AnimeGo, YummyAnime priority).
- Existing local history format and accounts retained. Only directly playable HTTPS streams are sent to AVPlayer. No browser embed view, proxy, or alternative website playback. AniBoom and CVH retain their existing resolvers. Kodik references are resolved natively using provider-issued playback parameters; a rejected or missing provider response stays unavailable. The live CI test checks AniDUB and AniStar separately; unit tests do not establish that the real streams are available.
- Tests added for source grouping, quality and history compatibility. Runtime validation is pending on macOS/Xcode; this environment has no Xcode or macos-ui. Known limitations: AniLibrix-only comments, downloads, torrent and upscaling were not ported. Live streams, API failures, full-screen and keyboard behavior must be verified on My Mac before merge.

Validation:
```sh
xcodebuild -project Smotri.xcodeproj -scheme Smotri -destination 'platform=macOS' test
```

## Second pass: native layout parity

The shared Xcode scheme explicitly includes SmotriTests (BuildAction + Testables), fixing the empty TestAction. Native layout metrics now follow the Vue sources: one 64-point toolbar, 5% base margin, responsive carousel min 175×250 and opacity 0.75, 220-point circular release avatar, 160×240 catalog posters, dense episode list with search and sort, player headline/time above the timeline and three control groups below with 90-point center play button. See UI_REFERENCE.md. Native fonts, SF Symbols and window chrome differ from Electron; pixel-perfect parity is not verified. Comments, downloads, PiP and unsupported reference features are not simulated.
