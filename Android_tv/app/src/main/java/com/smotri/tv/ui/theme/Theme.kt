package com.smotri.tv.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.material3.ProvideTextStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.sp
import androidx.compose.ui.graphics.Color
import androidx.tv.material3.MaterialTheme as TvTheme
import androidx.tv.material3.darkColorScheme as tvDarkColors

@Composable
fun SmotriTheme(content: @Composable () -> Unit) {
    val colors = darkColorScheme(
        primary = SmotriTheme.accent, onPrimary = Color.White,
        background = SmotriTheme.background, surface = SmotriTheme.surface,
        onBackground = Color(0xFFEEEEEE), onSurface = Color(0xFFEEEEEE),
        onSurfaceVariant = SmotriTheme.muted
    )
    TvTheme(
        colorScheme = tvDarkColors(
            primary = colors.primary, background = colors.background,
            surface = colors.surface, onSurface = colors.onSurface
        )
    ) {
        MaterialTheme(colorScheme = colors) {
            Surface(color = colors.background, contentColor = colors.onBackground) {
                ProvideTextStyle(TextStyle(letterSpacing = 0.sp), content)
            }
        }
    }
}
