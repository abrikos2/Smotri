package com.smotri.tv.ui.theme

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

object SmotriTheme {
    val background = Color(0xFF191B1C)
    val surface = Color(0xFF282828)
    val accent = Color(0xFFFE3635)
    val onSurface = Color(0xFFFFFFFF)
    val muted = Color(0xFFB2B2B2)

    val playerControlSize = 48.dp
    val playerPlaySize = 64.dp
    val playerControlSpacing = 8.dp
    val playerInset = 32.dp
    val sideInset: (Float) -> Dp = { width ->
        val v = width * 0.05f
        if (v < 16f) 16.dp else if (v > 64f) 64.dp else Dp(v)
    }

    val posterAspectRatio = 0.7f
    val minPosterWidth = 175.dp
    val minPosterHeight = 250.dp

    val releaseAvatar = 220.dp

    val speeds = listOf(0.25f, 0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 1.75f, 2.0f)
}
