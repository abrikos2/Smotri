package com.smotri.tv.navigation

sealed class Screen {
    object Main : Screen()
    data class TitleDetail(val titleId: String, val source: String) : Screen()
    data class Player(
        val source: String,
        val titleId: String,
        val episodeNumber: Double = 1.0,
        val playbackOptionId: String? = null
    ) : Screen()
    object Settings : Screen()
}
