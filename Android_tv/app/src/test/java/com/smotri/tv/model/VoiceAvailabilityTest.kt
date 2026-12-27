package com.smotri.tv.model

import org.junit.Assert.*
import org.junit.Test

class VoiceAvailabilityTest {
    private fun option(id: String, height: Int?, provider: String = "AniLiberty") =
        PlaybackOption(id, provider, "AniLiberty", PlaybackLocation.Direct("https://example.com/$id.m3u8"),
            provider, "AniLiberty", height, provider)

    private val group = VoiceGroup("1", "AniLiberty", listOf(
        option("fhd", 1080), option("hd", 720), option("sd", 480), option("alternate", null, "AnimeGo")
    ))

    @Test fun unknownIsNotAnAvailablePlayer() {
        val status = group.availability(null, emptySet(), mapOf("fhd" to false))
        assertEquals(2, status.players.size)
        assertEquals(0, status.working)
        assertTrue(status.failed.isEmpty())
        assertNull(status.players.first().available)
    }

    @Test fun failedHighResolutionDoesNotHideTheWholeStudio() {
        val status = group.availability(null, setOf("fhd"), mapOf("hd" to true, "alternate" to false))
        assertEquals("hd", status.playable.single().option.id)
        assertEquals("alternate", status.failed.single().option.id)
        assertEquals(1, status.working)
    }

    @Test fun currentSelectionIsStableAndPlaybackErrorsOverrideMetadata() {
        val options = mapOf("fhd" to true, "hd" to true, "sd" to true, "alternate" to true)
        val active = group.availability("sd", emptySet(), options)
        assertEquals("sd", active.playable.first().option.id)
        val failed = group.availability("sd", setOf("hd","sd","fhd"), options)
        assertEquals("alternate", failed.playable.single().option.id)
        assertEquals(1, failed.failed.size)
    }
}
