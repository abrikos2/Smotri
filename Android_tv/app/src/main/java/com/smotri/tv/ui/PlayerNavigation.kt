package com.smotri.tv.ui

internal enum class PlayerRow {
    TRANSPORT, TRACK, TOOLS;

    fun down() = if (this == TRANSPORT) TRACK else TOOLS
    fun up() = if (this == TOOLS) TRACK else TRANSPORT
}

internal enum class SegmentChoice {
    SKIP, WATCH;

    fun move(right: Boolean) = if (right) WATCH else SKIP
}

/** Skip disabled neighbours, including the previous/next buttons on single-episode titles. */
internal fun transportNeighbor(index: Int, right: Boolean, previous: Boolean, next: Boolean): Int? {
    val enabled = listOf(true, previous, next)
    return if (right) enabled.indices.firstOrNull { it > index && enabled[it] }
    else enabled.indices.lastOrNull { it < index && enabled[it] }
}
