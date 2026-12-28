package com.smotri.tv.ui

import android.graphics.drawable.BitmapDrawable
import android.util.LruCache
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.palette.graphics.Palette
import coil.compose.AsyncImage
import coil.imageLoader
import coil.request.ImageRequest
import com.smotri.tv.ui.theme.SmotriTheme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

@Composable
fun PosterImage(url: String?, title: String, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    var failed by remember(url) { mutableStateOf(url.isNullOrBlank()) }
    Box(modifier.background(SmotriTheme.surface), contentAlignment = Alignment.Center) {
        if (failed) {
            Text(title, Modifier.padding(8.dp), fontSize = 15.sp, textAlign = TextAlign.Center, maxLines = 5)
        } else {
            AsyncImage(
                model = remember(url, context) {
                    ImageRequest.Builder(context).data(url).allowHardware(false).crossfade(150).build()
                },
                contentDescription = title,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
                onError = { failed = true }
            )
        }
    }
}

private val swatches = LruCache<String, Int>(100)
internal fun clearSwatches() = swatches.evictAll()

@Composable
internal fun PosterBackdrop(poster: () -> String?) {
    // Keep focus changes local to the backdrop instead of rebuilding every shelf.
    val url = poster()
    val context = LocalContext.current
    var tint by remember { mutableStateOf(SmotriTheme.background) }
    LaunchedEffect(url) {
        if (url == null) {
            tint = SmotriTheme.background
            return@LaunchedEffect
        }
        delay(200)
        val rgb = swatches.get(url) ?: withContext(Dispatchers.Default) {
            val request = ImageRequest.Builder(context).data(url).allowHardware(false)
                // Let Palette do its own sampling. A separate thumbnail changes the muted swatch.
                .build()
            val bitmap = (context.imageLoader.execute(request).drawable as? BitmapDrawable)?.bitmap
            bitmap?.let {
                Palette.from(it).generate().getMutedColor(SmotriTheme.accent.toArgb())
                    .also { color -> swatches.put(url, color) }
            }
        }
        tint = rgb?.let { Color(it) } ?: SmotriTheme.background
    }
    val color by animateColorAsState(tint, tween(500), label = "poster color")
    Box(Modifier.fillMaxSize().drawWithCache {
        val base = color
        if (base == SmotriTheme.background) {
            onDrawBehind { drawRect(base) }
        } else {
            // Blend the black gradient into the opaque tint once, avoiding an extra
            // full-screen alpha pass while preserving the original endpoints.
            val radius = kotlin.math.hypot(size.width, size.height) / 2f
            val vector = Offset(0.17364818f * radius, -0.98480775f * radius)
            val center = Offset(size.width / 2, size.height / 2)
            val gradient = Brush.linearGradient(
                listOf(Color(0xEE000000).compositeOver(base), Color(0x55000000).compositeOver(base)),
                center - vector, center + vector
            )
            onDrawBehind { drawRect(gradient) }
        }
    })
}
