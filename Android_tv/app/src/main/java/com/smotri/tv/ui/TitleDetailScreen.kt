package com.smotri.tv.ui

import kotlinx.coroutines.launch
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.res.painterResource
import com.smotri.tv.R
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.text.HtmlCompat
import com.smotri.tv.model.*
import com.smotri.tv.ui.theme.SmotriTheme
import com.smotri.tv.viewmodel.*

private enum class DetailPanel { NONE, EPISODES, MORE, DESCRIPTION, RESET }
private enum class Action { CONTINUE, PLAY, RETRY, FAVORITE, MORE }

@Composable
fun TitleDetailScreen(
    viewModel: TitleDetailViewModel,
    onBack: () -> Unit,
    onOpenTitle: (TitleCardItem) -> Unit,
    onPlayEpisode: (Double, PlaybackOption?) -> Unit
) {
    val state by viewModel.state.collectAsState()
    val history by viewModel.history.collectAsState(emptyList())
    val visit by viewModel.visit.collectAsState(null)
    val category by viewModel.bookmark.collectAsState(null)
    val favorite = category == BookmarkCategory.FAVORITES
    val item = state.card
    Box(Modifier.fillMaxSize()) {
        if (item == null) {
            if (state.error == null) CircularProgressIndicator(Modifier.align(Alignment.Center))
            else Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(state.error.orEmpty(), fontSize = 20.sp)
                Spacer(Modifier.height(24.dp))
                ActionButton("ПОВТОРИТЬ", true, { false }, viewModel::load)
            }
            return@Box
        }
        val list = state.episodes
        val last = history.firstOrNull { progress -> list.any { it.number == progress.episodeNumber } }
        val resume = list.firstOrNull { it.number == last?.episodeNumber }
        val actions = buildList {
            if (resume != null) add(Action.CONTINUE)
            if (list.isNotEmpty()) add(Action.PLAY)
            else if (!state.loading && state.failures.isNotEmpty()) add(Action.RETRY)
            add(Action.FAVORITE)
            add(Action.MORE)
        }
        val rows = buildList {
            if (state.related.isNotEmpty()) add("Связанные релизы" to state.related)
            if (state.recommendations.isNotEmpty()) add("Рекомендации" to state.recommendations)
        }
        var panel by rememberSaveable { mutableStateOf(DetailPanel.NONE) }
        var actionIndex by rememberSaveable { mutableIntStateOf(0) }
        var row by rememberSaveable { mutableIntStateOf(-1) }
        var selected by remember { mutableStateOf<TitleCardItem?>(null) }
        val active = row.coerceAtMost(rows.lastIndex)

        val preferred = resume ?: list.firstOrNull()
        LaunchedEffect(preferred?.number, state.loading) {
            if (!state.loading && preferred != null) viewModel.prefetch(preferred.number)
        }
        val headerY by animateDpAsState(if (active < 0) 0.dp else (-384 - active * 230).dp, label = "header")
        val description = remember(state.description) {
            HtmlCompat.fromHtml(state.description.orEmpty(), HtmlCompat.FROM_HTML_MODE_COMPACT).toString().trim()
        }
        val play: (CatalogEpisode, PlaybackOption?) -> Unit = { ep, option ->
            panel = DetailPanel.NONE
            onPlayEpisode(ep.number, option)
        }
        BackHandler {
            when {
                panel != DetailPanel.NONE -> panel = DetailPanel.NONE
                active >= 0 -> row = -1
                else -> onBack()
            }
        }
        PosterBackdrop { if (active < 0) item.posterUrl else selected?.posterUrl }
        Box(Modifier.fillMaxSize().offset { IntOffset(0, headerY.roundToPx()) }) {
            Row(Modifier.fillMaxWidth().height(403.dp).padding(start = 56.dp, top = 48.dp, end = 56.dp)) {
                Column(Modifier.weight(1f).fillMaxHeight().padding(end = 56.dp, bottom = 58.dp)) {
                    Text(item.title, color = primaryText, fontSize = 34.sp, lineHeight = 44.sp,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                    state.original?.let {
                        Text(it, Modifier.padding(top = 5.dp), color = primaryText,
                            fontSize = 16.sp, lineHeight = 22.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Row(Modifier.padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(state.extra, Modifier.weight(1f, fill = false), color = primaryText, fontSize = 16.sp,
                            lineHeight = 21.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (list.any { e -> e.options.any { it.quality == 1080 } }) {
                            Image(painterResource(R.drawable.ic_fullhd), "Full HD",
                                Modifier.padding(start = 16.dp), colorFilter = ColorFilter.tint(primaryText))
                        }
                        state.favoriteCount?.let {
                            Text(it, Modifier.padding(start = 16.dp), fontSize = 16.sp,
                                lineHeight = 21.sp, color = primaryText)
                            Image(painterResource(if (favorite) R.drawable.ic_details_favorite_filled
                                else R.drawable.ic_details_favorite), "Добавили в избранное", colorFilter = ColorFilter.tint(primaryText))
                        }
                    }
                    state.announcement?.let {
                        Text(it, Modifier.padding(top = 8.dp).background(Color.White.copy(.10f), RoundedCornerShape(4.dp))
                            .padding(horizontal = 8.dp, vertical = 4.dp), color = primaryText,
                            fontSize = 14.sp, lineHeight = 19.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Spacer(Modifier.weight(1f))
                    Text(description, color = Color.White.copy(.78f), fontSize = 14.sp, lineHeight = 22.sp,
                        maxLines = 4, overflow = TextOverflow.Ellipsis)
                }
                PosterImage(item.posterUrl, item.title,
                    Modifier.width(250.dp).fillMaxHeight().shadow(16.dp, RoundedCornerShape(8.dp)))
            }
            Row(Modifier.offset(56.dp, 419.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                actions.forEachIndexed { i, action ->
                    val label = when (action) {
                        Action.CONTINUE -> "ПРОДОЛЖИТЬ"
                        Action.PLAY -> "СМОТРЕТЬ"
                        Action.RETRY -> "ПОВТОРИТЬ"
                        Action.FAVORITE -> when {
                            favorite -> "УБРАТЬ ИЗ ИЗБРАННОГО"
                            category != null -> "ПОСТАВИТЬ ЗВЕЗДУ"
                            else -> "ДОБАВИТЬ В ИЗБРАННОЕ"
                        }
                        Action.MORE -> "⋮"
                    }
                    ActionButton(label, active < 0 && panel == DetailPanel.NONE && i == actionIndex.coerceAtMost(actions.lastIndex), {
                        when (it) {
                            Key.DirectionLeft -> actionIndex = (i - 1).coerceAtLeast(0)
                            Key.DirectionRight -> actionIndex = (i + 1).coerceAtMost(actions.lastIndex)
                            Key.DirectionDown -> if (rows.isNotEmpty()) row = 0
                            Key.DirectionUp -> Unit
                            else -> return@ActionButton false
                        }
                        true
                    }) {
                        when (action) {
                            Action.CONTINUE -> resume?.let { play(it, null) }
                            Action.PLAY -> if (list.size == 1 && !state.loading) play(list.first(), null)
                                else panel = DetailPanel.EPISODES
                            Action.RETRY -> viewModel.load()
                            Action.FAVORITE -> viewModel.setBookmark(if (favorite) null else BookmarkCategory.FAVORITES)
                            Action.MORE -> panel = DetailPanel.MORE
                        }
                    }
                }
            }
            if (rows.isNotEmpty()) Canvas(Modifier.align(Alignment.BottomCenter).padding(bottom = 32.dp).size(40.dp, 16.dp)) {
                val ink = primaryText.copy(.75f)
                drawLine(ink, Offset(0f, 2.dp.toPx()), Offset(center.x, size.height - 2.dp.toPx()), 4.dp.toPx(), StrokeCap.Round)
                drawLine(ink, Offset(size.width, 2.dp.toPx()), Offset(center.x, size.height - 2.dp.toPx()), 4.dp.toPx(), StrokeCap.Round)
            }
        }
        rows.forEachIndexed { i, (title, cards) ->
            val y by animateDpAsState(when {
                active < 0 -> (550 + 230 * i).dp
                active == i -> 158.dp
                i > active -> (256 + (i - active) * 230).dp
                else -> (132 + (i - active) * 230).dp
            }, label = "related")
            PosterRail(title, CardList(cards, false), Modifier.offset { IntOffset(0, y.roundToPx()) }, active == i, active == i,
                false, { selected = it }, onOpenTitle, viewModel::load) {
                when (it) {
                    Key.DirectionUp -> row = i - 1
                    Key.DirectionDown -> row = (i + 1).coerceAtMost(rows.lastIndex)
                    else -> return@PosterRail it == Key.DirectionLeft
                }
                true
            }
        }
        val close = { panel = DetailPanel.NONE }
        when (panel) {
            DetailPanel.NONE -> Unit
            DetailPanel.EPISODES -> {
                PlayerChoices(list.map { ep ->
                    val progress = history.firstOrNull { it.episodeNumber == ep.number }
                    PlayerChoice(ep.displayTitle, progress?.progressHint)
                }, list.indexOf(resume), close) { i -> list.getOrNull(i)?.let { play(it, null) } }
            }
            DetailPanel.MORE -> {
                val hidden = visit?.hidden ?: (history.firstOrNull()?.hidden == true)
                val options = buildList {
                    add("О релизе")
                    if (visit != null || history.isNotEmpty()) add(if (hidden) "Вернуть в историю" else "Скрыть из истории")
                    if (history.isNotEmpty()) add("Сбросить прогресс")
                    add("Обновить данные")
                }
                ChoicePanel(options, 0, close, "Действия", false) { index ->
                    when {
                        index == 0 -> panel = DetailPanel.DESCRIPTION
                        index == options.lastIndex -> { close(); viewModel.load() }
                        index == 1 -> { viewModel.setHidden(!hidden); close() }
                        else -> panel = DetailPanel.RESET
                    }
                }
            }
            DetailPanel.RESET -> ChoicePanel(listOf("Отмена", "Сбросить прогресс на ТВ"), 0,
                { panel = DetailPanel.MORE }, "Сбросить прогресс?", false) {
                if (it == 1) viewModel.forget()
                close()
            }
            DetailPanel.DESCRIPTION -> DescriptionPanel(item.title, description.ifBlank { state.extra }, close)
        }
    }
}

@Composable
internal fun ActionButton(label: String, selected: Boolean, onKey: (Key) -> Boolean, onClick: () -> Unit) {
    ActionFace(label, selected, Modifier.remoteButton(selected, onKey, onClick))
}

@Composable
internal fun ActionFace(label: String, selected: Boolean, modifier: Modifier = Modifier) {
    val more = label == "⋮"
    val size = if (more) Modifier.size(48.dp) else Modifier.height(48.dp).widthIn(min = 122.dp)
    val zoom by animateFloatAsState(if (selected) 1.1f else 1f, tween(150), label = "action focus")
    Box(size.graphicsLayer { scaleX = zoom; scaleY = zoom }
        .shadow(if (selected) 6.dp else 0.dp, RoundedCornerShape(24.dp))
        .background(if (selected) Color.White else Color.White.copy(.10f), RoundedCornerShape(24.dp))
        .then(modifier).padding(horizontal = if (more) 0.dp else 24.dp),
        contentAlignment = Alignment.Center) {
        val tint = if (selected) SmotriTheme.background else primaryText
        if (more) Image(painterResource(R.drawable.ic_more_vert), "Ещё", Modifier.size(24.dp),
            colorFilter = ColorFilter.tint(tint))
        else Text(label, color = tint, fontFamily = condensed, fontSize = 16.sp, maxLines = 1)
    }
}

@Composable
private fun DescriptionPanel(title: String, body: String, close: () -> Unit) {
    val scroll = rememberScrollState()
    val scope = rememberCoroutineScope()
    val step = with(androidx.compose.ui.platform.LocalDensity.current) { 96.dp.toPx() }
    Box(Modifier.fillMaxSize().background(Color.Black.copy(.6f))) {
        Column(Modifier.align(Alignment.CenterEnd).width(520.dp).fillMaxHeight().background(SmotriTheme.surface)
            .remoteButton(true, {
                when (it) {
                    Key.DirectionDown -> scope.launch { scroll.animateScrollBy(step) }
                    Key.DirectionUp -> scope.launch { scroll.animateScrollBy(-step) }
                    Key.DirectionLeft -> close()
                    else -> return@remoteButton false
                }
                true
            }, close).verticalScroll(scroll).padding(36.dp)) {
            Text(title, fontSize = 25.sp, lineHeight = 30.sp)
            Text(body, Modifier.padding(top = 20.dp), fontSize = 16.sp, lineHeight = 24.sp)
        }
    }
}
