package com.smotri.tv.playback

import com.smotri.tv.model.PlaybackSegment
import com.smotri.tv.model.PlaybackSkipMarkers

internal enum class SegmentKind { OPENING, ENDING }
internal data class ActiveSegment(val kind: SegmentKind, val startMs: Long, val endMs: Long)

internal fun PlaybackSkipMarkers?.activeSegment(positionMs: Long, durationMs: Long): ActiveSegment? {
    fun PlaybackSegment?.active(kind: SegmentKind): ActiveSegment? {
        val startMs = this?.start?.times(1000)?.takeIf { it.isFinite() && it >= 0 }?.toLong() ?: return null
        val endMs = stop?.times(1000)?.takeIf { it.isFinite() }?.toLong() ?: return null
        val end = if (durationMs > 0) endMs.coerceAtMost(durationMs) else endMs
        return if (positionMs in startMs until end) ActiveSegment(kind, startMs, end) else null
    }
    return this?.opening.active(SegmentKind.OPENING) ?: this?.ending.active(SegmentKind.ENDING)
        ?: this?.credits?.firstNotNullOfOrNull { it.active(SegmentKind.ENDING) }
}

/** Mirrors PlaybackSkipCountdown on macOS. Only advancing media time counts toward the delay. */
internal class SkipCountdown {
    private var active: ActiveSegment? = null
    private var lastPosition: Long? = null
    private var elapsed = 0L
    private var issued = false
    val remainingSeconds: Int get() = ((5_000L - elapsed).coerceAtLeast(0) + 999).toInt() / 1_000

    fun update(segment: ActiveSegment?, positionMs: Long, advancing: Boolean): Boolean {
        val delta = lastPosition?.let { positionMs - it } ?: 0
        if (active != segment || segment == null || delta < -500 || delta > 3_000) {
            elapsed = 0
            issued = false
        } else if (advancing && delta > 0) {
            elapsed += delta
        }
        active = segment
        lastPosition = positionMs
        if (segment == null || !advancing || issued || elapsed < 5_000) return false
        issued = true
        return true
    }
}
