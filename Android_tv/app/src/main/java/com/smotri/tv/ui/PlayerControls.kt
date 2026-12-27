package com.smotri.tv.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.smotri.tv.R
import com.smotri.tv.model.episodeLabel
import com.smotri.tv.ui.theme.SmotriTheme
import com.smotri.tv.viewmodel.PlayerState
import java.util.Locale

internal val Float.speedLabel get() = toString().removeSuffix(".0").replace('.', ',') + "×"
internal enum class PlayerPanel { NONE, VOICE, PLAYER, QUALITY, SPEED, EPISODES, END }
internal val transportTools = listOf(PlayerPanel.QUALITY, PlayerPanel.SPEED, PlayerPanel.EPISODES)

fun clock(ms: Long): String {
    val total = ms.coerceAtLeast(0) / 1000
    return if (total >= 3600) String.format(Locale.ROOT, "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        else String.format(Locale.ROOT, "%d:%02d", total / 60, total % 60)
}

internal fun qualityIcon(height: Int): Int = when {
    height >= 1080 -> R.drawable.ic_quality_full_hd_base
    height >= 720 -> R.drawable.ic_quality_hd_base
    else -> R.drawable.ic_quality_sd_base
}

@Composable
internal fun PlayerControls(
    state: PlayerState, playing: Boolean, ended: Boolean, position: Long, duration: Long, buffered: Long,
    row: PlayerRow, selected: Int, tool: Int, previous: Boolean, next: Boolean,
    quality: Int?,
    active: Boolean, seeking: Boolean
) {
    Box(Modifier.fillMaxSize().background(Color.Black.copy(.5f))) {
        if (!seeking) {
            Column(Modifier.align(Alignment.BottomStart).fillMaxWidth()
                .padding(start = 56.dp, end = 56.dp, bottom = 190.dp)) {
                Text(state.card?.title.orEmpty(), color = primaryText, fontSize = 34.sp,
                    fontWeight = FontWeight.Light, lineHeight = 40.sp, maxLines = 2,
                    overflow = TextOverflow.Ellipsis)
                Text("Серия ${state.episodeNumber.episodeLabel()}", Modifier.padding(top = 8.dp),
                    color = primaryText, fontSize = 16.sp, lineHeight = 22.sp)
            }
            Row(Modifier.align(Alignment.BottomStart).padding(start = 44.dp, bottom = 124.dp),
                horizontalArrangement = Arrangement.spacedBy(32.dp)) {
                val playLabel = when { ended -> "С начала"; playing -> "Пауза"; else -> "Смотреть" }
                listOf(playLabel, "Предыдущая серия", "Следующая серия").forEachIndexed { index, label ->
                    val enabled = when (index) { 1 -> previous; 2 -> next; else -> true }
                    Control(label, active && row == PlayerRow.TRANSPORT && selected == index, enabled) {
                        TransportIcon(index, playing, ended)
                    }
                }
            }
            Row(Modifier.align(Alignment.BottomStart).padding(start = 44.dp, bottom = 48.dp),
                horizontalArrangement = Arrangement.spacedBy(32.dp)) {
                transportTools.forEachIndexed { index, control ->
                    val label = when (control) {
                        PlayerPanel.QUALITY -> "Качество"
                        PlayerPanel.SPEED -> "Скорость"
                        else -> "Серии"
                    }
                    val focused = active && row == PlayerRow.TOOLS && tool == index
                    Control(label, focused) {
                        when (control) {
                            PlayerPanel.QUALITY -> if (quality == null) {
                                Text("АВТО", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                            } else Image(painterResource(qualityIcon(quality)), null, Modifier.size(32.dp))
                            else -> Image(painterResource(if (control == PlayerPanel.SPEED) R.drawable.ic_play_speed
                                else R.drawable.ic_playlist_play_black_24dp), null, Modifier.size(32.dp))
                        }
                    }
                }
            }
        }
        val focused = row == PlayerRow.TRACK && (active || seeking)
        Canvas(Modifier.align(Alignment.BottomCenter).fillMaxWidth()
            .padding(start = 56.dp, end = 56.dp, bottom = 98.dp).height(24.dp)) {
            val stroke = (if (focused) 6.dp else 4.dp).toPx()
            val thumb = (if (focused) 6.dp else 2.dp).toPx()
            val start = Offset(thumb, center.y)
            fun x(at: Long): Float {
                val fraction = (at.toFloat() / duration.coerceAtLeast(1)).coerceIn(0f, 1f)
                return thumb + fraction * (size.width - 2 * thumb)
            }
            fun drawTo(x: Float, color: Color) {
                drawLine(color, start, Offset(x, center.y), stroke, StrokeCap.Round)
            }
            drawTo(size.width - thumb, Color.White.copy(.5f))
            drawTo(x(buffered), Color.White.copy(.6f))
            drawTo(x(position), SmotriTheme.accent)
            drawCircle(Color.White, thumb, Offset(x(position), center.y))
        }
        val total = if (duration > 0) clock(duration) else "–:––"
        Text("${clock(position)}   /   $total", Modifier.align(Alignment.BottomEnd).padding(end = 56.dp, bottom = 71.dp),
            color = Color.White.copy(.7f), fontSize = 12.sp, lineHeight = 16.sp)
    }
}

@Composable
internal fun SegmentActions(choice: SegmentChoice, seconds: Int?, modifier: Modifier = Modifier) {
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        val label = seconds?.takeIf { it > 0 }?.let { "ПРОПУСТИТЬ ($it)" } ?: "ПРОПУСТИТЬ"
        ActionFace(label, choice == SegmentChoice.SKIP, Modifier.semantics { selected = choice == SegmentChoice.SKIP })
        ActionFace("СМОТРЕТЬ", choice == SegmentChoice.WATCH, Modifier.semantics { selected = choice == SegmentChoice.WATCH })
    }
}

@Composable
private fun Control(label: String, focused: Boolean, enabled: Boolean = true, content: @Composable () -> Unit) {
    val tint by animateColorAsState(if (focused) Color.White.copy(.25f) else Color.Transparent,
        tween(100), label = "player focus")
    Box(Modifier.size(48.dp).background(tint, CircleShape)
        .graphicsLayer { alpha = if (enabled) 1f else .45f }
        .semantics { contentDescription = label; selected = focused }, contentAlignment = Alignment.Center) { content() }
}

@Composable
private fun TransportIcon(index: Int, playing: Boolean, ended: Boolean) {
    Canvas(Modifier.size(32.dp)) {
        val u = size.width / 24f
        fun point(x: Number, y: Number) = Offset(x.toFloat() * u, y.toFloat() * u)
        fun triangle(x: Int, end: Int, half: Int) = drawPath(Path().apply {
            moveTo(x * u, (12 - half) * u)
            lineTo(end * u, 12 * u)
            lineTo(x * u, (12 + half) * u)
            close()
        }, Color.White)
        when {
            index == 1 || index == 2 -> {
                val forward = index == 2
                triangle(if (forward) 6 else 18, if (forward) 14 else 10, 6)
                drawRect(Color.White, point(if (forward) 16 else 6, 6), Size(2 * u, 12 * u))
            }
            ended -> {
                drawArc(Color.White, -85f, 295f, false, point(4, 4), Size(16 * u, 16 * u),
                    style = Stroke(2 * u, cap = StrokeCap.Round))
                triangle(12, 6, 4)
            }
            playing -> {
                drawRect(Color.White, point(6, 5), Size(4 * u, 14 * u))
                drawRect(Color.White, point(14, 5), Size(4 * u, 14 * u))
            }
            else -> triangle(8, 19, 7)
        }
    }
}
