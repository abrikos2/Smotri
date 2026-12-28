package com.smotri.tv.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.*
import androidx.compose.ui.focus.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.key.*
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import com.smotri.tv.model.TitleCardItem
import com.smotri.tv.model.descriptionLine
import com.smotri.tv.ui.theme.SmotriTheme
import com.smotri.tv.viewmodel.CardList

internal val condensed = FontFamily(android.graphics.Typeface.create("sans-serif-condensed", android.graphics.Typeface.NORMAL))
internal val primaryText = Color(0xFFEEEEEE)

internal fun Modifier.arrows(handle: (Key) -> Boolean) = onPreviewKeyEvent {
    it.type == KeyEventType.KeyDown && handle(it.key)
}

@Composable
internal fun Modifier.remoteButton(
    selected: Boolean,
    onKey: (Key) -> Boolean = { false },
    onClick: () -> Unit
): Modifier {
    val focus = remember { FocusRequester() }
    LaunchedEffect(selected) { if (selected) focus.requestFocus() }
    return this.focusRequester(focus).arrows(onKey)
        .clickable(remember { MutableInteractionSource() }, indication = null,
            role = Role.Button, onClick = onClick)
}

@Composable
internal fun SearchOrb(modifier: Modifier, focused: Boolean) {
    Box(
        modifier.size(52.dp).scale(if (focused) 1.2f else 1f)
            .shadow(if (focused) 10.dp else 3.dp, CircleShape)
            .background(SmotriTheme.accent, CircleShape)
            .semantics { contentDescription = "Поиск" },
        contentAlignment = Alignment.Center
    ) {
        Canvas(Modifier.size(24.dp)) {
            drawCircle(Color.White, 7.4.dp.toPx(), Offset(9.dp.toPx(), 9.dp.toPx()), style = Stroke(2.7.dp.toPx()))
            drawLine(Color.White, Offset(14.dp.toPx(), 14.dp.toPx()), Offset(23.dp.toPx(), 23.dp.toPx()), 2.7.dp.toPx())
        }
    }
}

@Composable
internal fun PageTitle(text: String) {
    Text(text, fontSize = 44.sp, fontWeight = FontWeight.Light, color = primaryText,
        lineHeight = 52.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
}

@Composable
internal fun CardCaption(item: TitleCardItem, modifier: Modifier) {
    Column(modifier) {
        Text(item.title, color = primaryText, fontSize = 20.sp, lineHeight = 25.sp, maxLines = 1,
            overflow = TextOverflow.Ellipsis)
        Text(remember(item) { item.descriptionLine() }, color = SmotriTheme.muted, fontSize = 16.sp, lineHeight = 22.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
internal fun PosterCard(
    item: TitleCardItem,
    focused: Boolean,
    modifier: Modifier = Modifier,
    dim: Boolean = false,
    zoom: Float = 1.14f
) {
    val scale by animateFloatAsState(if (focused) zoom else 1f, label = "card focus")
    val cardShape = remember { RoundedCornerShape(2.dp) }
    Box(
        modifier.zIndex(if (focused) 1f else 0f)
            .graphicsLayer {
                // Read the animated value during layer updates, not composition.
                scaleX = scale
                scaleY = scale
                shadowElevation = if (focused) 12.dp.toPx() else 0f
                shape = cardShape
                clip = true
            },
        contentAlignment = Alignment.Center
    ) {
        if (item.source == "schedule") {
            Box(Modifier.fillMaxSize().background(SmotriTheme.surface))
            Canvas(Modifier.size(32.dp)) {
                val stroke = 4.dp.toPx()
                drawLine(primaryText, Offset(0f, center.y), Offset(size.width, center.y), stroke)
                drawLine(primaryText, Offset(center.x, 1.dp.toPx()), Offset(size.width - 1.dp.toPx(), center.y), stroke)
                drawLine(primaryText, Offset(center.x, size.height - 1.dp.toPx()), Offset(size.width - 1.dp.toPx(), center.y), stroke)
            }
        } else {
            PosterImage(item.posterUrl, item.title, Modifier.fillMaxSize())
        }
        if (item.progress > 0f) {
            Box(Modifier.align(Alignment.BottomStart).fillMaxWidth().height(4.dp).background(Color.Black.copy(.6f))) {
                Box(Modifier.fillMaxWidth(item.progress).fillMaxHeight().background(SmotriTheme.accent))
            }
        }
        if (dim) Box(Modifier.fillMaxSize().background(Color.Black.copy(.6f)))
    }
}

@Composable
internal fun PosterRail(
    label: String,
    cards: CardList,
    modifier: Modifier,
    active: Boolean,
    focused: Boolean,
    compact: Boolean,
    onSelect: (TitleCardItem) -> Unit,
    onOpen: (TitleCardItem) -> Unit,
    onRetry: () -> Unit,
    onDirection: (Key) -> Boolean
) {
    var position by rememberSaveable { mutableIntStateOf(0) }
    val index = position.coerceIn(0, cards.items.lastIndex.coerceAtLeast(0))
    val current = cards.items.getOrNull(index)
    val listState = rememberLazyListState()
    val ratio by animateFloatAsState(if (compact) .8f else 1f, label = "rail scale")
    LaunchedEffect(active, current) { if (active && current != null) onSelect(current) }
    val scrollTarget = (index - 2).coerceAtLeast(0)
    LaunchedEffect(scrollTarget, current != null) {
        if (current != null && (listState.firstVisibleItemIndex != scrollTarget ||
                listState.firstVisibleItemScrollOffset != 0)) {
            listState.animateScrollToItem(scrollTarget)
        }
    }
    val keys: (Key) -> Boolean = {
        when {
            it == Key.DirectionLeft && index > 0 -> { position = index - 1; true }
            it == Key.DirectionRight -> { position = (index + 1).coerceAtMost(cards.items.lastIndex.coerceAtLeast(0)); true }
            else -> onDirection(it)
        }
    }
    Box(modifier.fillMaxWidth().height(325.dp)) {
        if (!compact) {
            Text(label, Modifier.offset(56.dp, if (active) (-1).dp else 7.dp), color = Color.White.copy(if (active) 1f else .5f),
                fontFamily = condensed, fontSize = 20.sp, lineHeight = 26.sp)
        }
        val rowModifier = Modifier.offset(y = 24.dp).fillMaxWidth()
            .height(185.dp + 32.dp)
            .graphicsLayer {
                // Keep Coil and LazyRow at the expanded size throughout the transition.
                // The original 16 dp of top clearance stays fixed as the rail scales.
                transformOrigin = TransformOrigin(0f, 0f)
                scaleX = ratio
                scaleY = ratio
                translationY = 16.dp.toPx() * (1f - ratio)
            }
            .semantics { contentDescription = current?.title ?: label }
            .remoteButton(focused, keys) {
                if (current != null) onOpen(current) else if (!cards.loading) onRetry()
            }
        if (current == null) {
            Box(rowModifier.padding(start = if (compact) 0.dp else 56.dp, top = 16.dp, bottom = 16.dp)) {
                Box(Modifier.width(130.dp).fillMaxHeight().background(SmotriTheme.surface)
                    .border(if (focused) 2.dp else 0.dp, if (focused) Color.White else Color.Transparent),
                    contentAlignment = Alignment.Center) {
                    if (cards.loading) CircularProgressIndicator(Modifier.size(32.dp))
                    else Text(if (cards.failed) "Повторить" else "Обновить", fontSize = 15.sp)
                }
            }
        } else {
            LazyRow(
                modifier = rowModifier, state = listState, userScrollEnabled = false,
                contentPadding = PaddingValues(start = if (compact) 0.dp else 56.dp, end = 56.dp, top = 16.dp, bottom = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                itemsIndexed(cards.items, key = { _, item -> item.source + ":" + item.id }) { i, item ->
                    PosterCard(item, focused && i == index, Modifier.size(130.dp, 185.dp), dim = !active)
                }
            }
        }
        if (!compact && active) {
            val caption = Modifier.offset(y = 255.dp).padding(horizontal = 56.dp)
            if (current != null) CardCaption(current, caption)
            else if (!cards.loading) Text(if (cards.failed) "Не удалось загрузить список" else "Список пуст", caption)
        }
    }
}
