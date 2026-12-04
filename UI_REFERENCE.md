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
