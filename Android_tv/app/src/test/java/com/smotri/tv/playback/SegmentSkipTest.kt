package com.smotri.tv.playback

import com.smotri.tv.model.PlaybackSegment
import com.smotri.tv.model.PlaybackSkipMarkers
import org.junit.Assert.*
import org.junit.Test

class SegmentSkipTest {
    private val markers = PlaybackSkipMarkers(PlaybackSegment(0.0, 25.0), PlaybackSegment(40.0, 70.0))
    private val opening = markers.activeSegment(0, 65_000)
    private val ending = markers.activeSegment(40_000, 65_000)

    @Test fun markersRespectTheVideoAndIgnoreInvalidBounds() {
        assertEquals(25_000L, opening?.endMs)
        assertEquals(65_000L, ending?.endMs)
        assertNull(markers.activeSegment(25_000, 65_000))
        assertNull(markers.activeSegment(65_000, 65_000))
        for (invalid in listOf(-1.0, null, Double.NaN, Double.POSITIVE_INFINITY, 0.0)) {
            assertNull(PlaybackSkipMarkers(PlaybackSegment(0.0, invalid)).activeSegment(0, 0))
            assertNull(PlaybackSkipMarkers(PlaybackSegment(invalid, 0.0)).activeSegment(0, 0))
        }
    }

    @Test fun countdownOnlyCountsAdvancingPlaybackAndIssuesOnce() {
        val timer = SkipCountdown()
        assertFalse(timer.update(opening, 0, true))
        assertFalse(timer.update(opening, 2_500, true))
        repeat(30) { assertFalse(timer.update(opening, 2_500, false)) }
        assertEquals(3, timer.remainingSeconds)
        assertTrue(timer.update(opening, 5_000, true))
        assertFalse(timer.update(opening, 6_000, true))
        assertFalse(timer.update(ending, 41_000, true))
        assertEquals(5, timer.remainingSeconds)
    }

    @Test fun jumpsAndCancellationResetTheCountdown() {
        val timer = SkipCountdown()
        for (ms in listOf(0L, 2_000L, 4_000L, 11_000L, 12_500L, 6_000L, 8_000L, 10_000L)) {
            assertFalse(timer.update(opening, ms, true))
        }
        assertEquals(1, timer.remainingSeconds)
        assertFalse(timer.update(null, 11_000, true))
        assertEquals(5, timer.remainingSeconds)
        assertFalse(timer.update(opening, 12_000, true))
    }
}
