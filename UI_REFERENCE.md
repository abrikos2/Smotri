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
