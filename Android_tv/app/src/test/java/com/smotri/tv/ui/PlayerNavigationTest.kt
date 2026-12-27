package com.smotri.tv.ui

import org.junit.Assert.*
import org.junit.Test

class PlayerNavigationTest {
    @Test fun verticalArrowsStayOnTheThreeTransportRows() {
        assertEquals(PlayerRow.TRACK, PlayerRow.TRANSPORT.down())
        assertEquals(PlayerRow.TOOLS, PlayerRow.TRACK.down())
        assertEquals(PlayerRow.TOOLS, PlayerRow.TOOLS.down())
        assertEquals(PlayerRow.TRACK, PlayerRow.TOOLS.up())
        assertEquals(PlayerRow.TRANSPORT, PlayerRow.TRACK.up())
        assertEquals(PlayerRow.TRANSPORT, PlayerRow.TRANSPORT.up())
    }

    @Test fun skipAndWatchHoldFocusInsideThePrompt() {
        assertEquals(SegmentChoice.WATCH, SegmentChoice.SKIP.move(true))
        assertEquals(SegmentChoice.WATCH, SegmentChoice.WATCH.move(true))
        assertEquals(SegmentChoice.SKIP, SegmentChoice.WATCH.move(false))
        assertEquals(SegmentChoice.SKIP, SegmentChoice.SKIP.move(false))
    }

    @Test fun disabledNeighborsDoNotTrapTheCursor() {
        assertNull(transportNeighbor(0, true, false, false))
        assertNull(transportNeighbor(1, true, true, false))
        assertEquals(2, transportNeighbor(0, true, false, true))
        assertEquals(0, transportNeighbor(2, false, false, true))
    }
}
