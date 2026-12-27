package com.smotri.tv.model

import com.smotri.tv.model.PlaybackProviderID
import org.junit.Test
import org.junit.Assert.*

class VoiceGroupsTest {

    @Test
    fun dubbingDisplayName_knownStudio_returnsCanonical() {
        assertEquals("AniLiberty", dubbingDisplayName("анилибрия"))
        assertEquals("AniDUB", dubbingDisplayName("анидаб"))
        assertEquals("SHIZA Project", dubbingDisplayName("shiza"))
        assertEquals("Субтитры", dubbingDisplayName("субтитры"))
    }

    @Test
    fun dubbingDisplayName_unknownStudio_returnsOriginal() {
        assertEquals("Some Studio", dubbingDisplayName("Some Studio"))
    }

    @Test
    fun dubbingDisplayName_directStudioName() {
        assertEquals("AniLiberty", dubbingDisplayName("AniLiberty"))
        assertEquals("AniDUB", dubbingDisplayName("Анидаб"))
    }

    @Test
    fun normalizedPlayerName_knownPlayer_returnsCanonical() {
        assertEquals("Kodik", normalizedPlayerName("kodik"))
        assertEquals("CVH", normalizedPlayerName("cvh"))
        assertEquals("AniBoom", normalizedPlayerName("aniboom"))
    }

    @Test
    fun dubbingIdentity_unknown_returnsNull() {
        assertNull(dubbingIdentity("Неизвестная озвучка"))
        assertNull(dubbingIdentity(""))
    }

    @Test
    fun orderedPlaybackOptions_deduplicatesById() {
        val opt1 = PlaybackOption(
            id = "a", source = "AniLiberty", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/a.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 720, playerName = "AniLiberty"
        )
        val opt2 = PlaybackOption(
            id = "a", source = "AniLiberty", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/a.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 720, playerName = "AniLiberty"
        )
        val result = orderedPlaybackOptions(listOf(opt1, opt2))
        assertEquals(1, result.size)
    }

    @Test
    fun orderedPlaybackOptions_priorityByProvider() {
        val yummy = PlaybackOption(
            id = "y", source = "YummyAnime", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/y.m3u8"),
            providerId = PlaybackProviderID.YUMMY, studio = "CVH",
            quality = 720, playerName = "CVH"
        )
        val liberty = PlaybackOption(
            id = "l", source = "AniLiberty", label = "1080p",
            location = PlaybackLocation.Direct("https://example.com/l.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 1080, playerName = "AniLiberty"
        )
        val result = orderedPlaybackOptions(listOf(yummy, liberty))
        assertEquals("l", result[0].id)
        assertEquals("y", result[1].id)
    }

    @Test
    fun orderedPlaybackOptions_higherQualityFirst() {
        val opt480 = PlaybackOption(
            id = "480", source = "AniLiberty", label = "480p",
            location = PlaybackLocation.Direct("https://example.com/480.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 480, playerName = "AniLiberty"
        )
        val opt1080 = PlaybackOption(
            id = "1080", source = "AniLiberty", label = "1080p",
            location = PlaybackLocation.Direct("https://example.com/1080.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 1080, playerName = "AniLiberty"
        )
        val result = orderedPlaybackOptions(listOf(opt480, opt1080))
        assertEquals("1080", result[0].id)
        assertEquals("480", result[1].id)
    }

    @Test
    fun playbackVoiceGroups_groupsByVoiceKey() {
        val opt1 = PlaybackOption(
            id = "1", source = "AniLiberty", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/1.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 720, playerName = "AniLiberty"
        )
        val opt2 = PlaybackOption(
            id = "2", source = "AniLiberty", label = "1080p",
            location = PlaybackLocation.Direct("https://example.com/2.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 1080, playerName = "AniLiberty"
        )
        val yummyOpt = PlaybackOption(
            id = "3", source = "YummyAnime", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/3.m3u8"),
            providerId = PlaybackProviderID.YUMMY, studio = "SHIZA Project",
            quality = 720, playerName = "CVH"
        )

        val groups = playbackVoiceGroups(listOf(opt1, opt2, yummyOpt))
        assertEquals(2, groups.size)
        assertEquals("AniLiberty", groups[0].name)
        assertEquals(2, groups[0].variants.size)
        assertEquals("SHIZA Project", groups[1].name)
        assertEquals(1, groups[1].variants.size)
    }

    @Test
    fun playbackCandidates_prefersSameVoice() {
        val preferred = PlaybackOption(
            id = "pref", source = "AniLiberty", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/pref.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 720, playerName = "AniLiberty"
        )
        val sameVoice = PlaybackOption(
            id = "same", source = "AniLiberty", label = "1080p",
            location = PlaybackLocation.Direct("https://example.com/same.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 1080, playerName = "AniLiberty"
        )
        val otherVoice = PlaybackOption(
            id = "other", source = "YummyAnime", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/other.m3u8"),
            providerId = PlaybackProviderID.YUMMY, studio = "CVH",
            quality = 720, playerName = "CVH"
        )

        val result = playbackCandidates(preferred, listOf(preferred, sameVoice, otherVoice),
            failed = emptySet(), allowOtherVoices = false)
        assertTrue(result.contains(preferred))
        assertTrue(result.contains(sameVoice))
        assertFalse(result.contains(otherVoice))

        val result2 = playbackCandidates(preferred, listOf(preferred, sameVoice, otherVoice),
            failed = emptySet(), allowOtherVoices = true)
        assertTrue(result2.contains(preferred))
        assertTrue(result2.contains(sameVoice))
        assertTrue(result2.contains(otherVoice))
    }

    @Test
    fun playbackCandidates_excludesFailed() {
        val preferred = PlaybackOption(
            id = "pref", source = "AniLiberty", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/pref.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 720, playerName = "AniLiberty"
        )
        val result = playbackCandidates(preferred, listOf(preferred),
            failed = setOf("pref"), allowOtherVoices = false)
        assertTrue(result.isEmpty())
    }

    @Test
    fun voicePreference_match_findsBestOption() {
        val pref = VoicePreference(studio = "aniliberty", provider = PlaybackProviderID.ANILIBERTY,
            player = "AniLiberty", quality = 720)
        val opt720 = PlaybackOption(
            id = "720", source = "AniLiberty", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/720.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 720, playerName = "AniLiberty"
        )
        val opt1080 = PlaybackOption(
            id = "1080", source = "AniLiberty", label = "1080p",
            location = PlaybackLocation.Direct("https://example.com/1080.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 1080, playerName = "AniLiberty"
        )
        val matched = pref.match(listOf(opt720, opt1080))
        assertNotNull(matched)
        val matchedId = matched?.id
        assertEquals("720", matchedId)
    }

    @Test
    fun voicePreference_match_differentProvider_penalized() {
        val pref = VoicePreference(studio = "aniliberty", provider = PlaybackProviderID.ANILIBERTY,
            player = "AniLiberty", quality = 720)
        val libertyOpt = PlaybackOption(
            id = "lib", source = "AniLiberty", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/lib.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 720, playerName = "AniLiberty"
        )
        val yummyOpt = PlaybackOption(
            id = "yum", source = "YummyAnime", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/yum.m3u8"),
            providerId = PlaybackProviderID.YUMMY, studio = "AniLiberty",
            quality = 720, playerName = "CVH"
        )
        val matched = pref.match(listOf(yummyOpt, libertyOpt))
        assertNotNull(matched)
        val matchedId = matched?.id
        assertEquals("lib", matchedId)
    }

    @Test
    fun playbackPriorities_ordered_ranksByVoicesAndPlayers() {
        val priorities = PlaybackPriorities(
            voices = listOf("SHIZA Project", "AniLiberty"),
            players = listOf("CVH", "Kodik")
        )
        assertTrue(priorities.enabled)

        val shizaCVH = PlaybackOption(
            id = "1", source = "YummyAnime", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/1.m3u8"),
            providerId = PlaybackProviderID.YUMMY, studio = "SHIZA Project",
            quality = 720, playerName = "CVH"
        )
        val libertyAniLiberty = PlaybackOption(
            id = "2", source = "AniLiberty", label = "1080p",
            location = PlaybackLocation.Direct("https://example.com/2.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 1080, playerName = "AniLiberty"
        )
        val result = priorities.ordered(listOf(libertyAniLiberty, shizaCVH))
        assertEquals("1", result[0].id)
    }

    @Test
    fun playbackPriorities_disabled_returnsOriginalOrder() {
        val priorities = PlaybackPriorities()
        assertFalse(priorities.enabled)
        val opt = PlaybackOption(
            id = "x", source = "AniLiberty", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/x.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 720, playerName = "AniLiberty"
        )
        val result = priorities.ordered(listOf(opt))
        assertEquals(1, result.size)
        assertEquals("x", result[0].id)
    }

    @Test
    fun playbackOption_voiceKey_forAniLiberty_usesProviderId() {
        val opt = PlaybackOption(
            id = "1", source = "AniLiberty", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/1.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 720, playerName = "AniLiberty"
        )
        assertEquals("aniliberty", opt.voiceKey)
    }

    @Test
    fun playbackOption_historyVoice_aniliberty_returnsNull() {
        val opt = PlaybackOption(
            id = "1", source = "AniLiberty", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/1.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 720, playerName = "AniLiberty"
        )
        assertNull(opt.historyVoice)
    }

    @Test
    fun playbackOption_historyVoice_yummy_returnsLabel() {
        val opt = PlaybackOption(
            id = "1", source = "YummyAnime", label = "CVH · 720p",
            location = PlaybackLocation.Direct("https://example.com/1.m3u8"),
            providerId = PlaybackProviderID.YUMMY, studio = "CVH",
            quality = 720, playerName = "CVH"
        )
        assertEquals("YummyAnime · CVH · 720p", opt.historyVoice)
    }
}
