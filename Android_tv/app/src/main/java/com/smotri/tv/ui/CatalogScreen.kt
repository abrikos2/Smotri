package com.smotri.tv.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.smotri.tv.model.TitleCardItem
import com.smotri.tv.ui.theme.SmotriTheme
import com.smotri.tv.viewmodel.MainViewModel
import java.time.Year

private val seasons = mapOf("winter" to "Зима", "spring" to "Весна", "summer" to "Лето", "autumn" to "Осень")

@Composable
internal fun CatalogScreen(viewModel: MainViewModel, open: (TitleCardItem) -> Unit, search: () -> Unit) {
    val list by viewModel.catalog.collectAsState()
    val filter by viewModel.filter.collectAsState()
    val genres by viewModel.genres.collectAsState()
    var focus by rememberSaveable { mutableIntStateOf(2) }
    var control by rememberSaveable { mutableIntStateOf(0) }
    var panel by rememberSaveable { mutableStateOf(false) }
    var index by rememberSaveable { mutableIntStateOf(0) }
    val current = list.items.getOrNull(index)
    val grid = rememberLazyGridState()
    val labels = listOf(
        filter.year?.toString() ?: "Все годы",
        seasons[filter.season] ?: "Все сезоны",
        genres.firstOrNull { it.id == filter.genre }?.name ?: "Все жанры",
        if (filter.popular) "По популярности" else "По новизне",
        if (filter.completed) "Только завершенные" else "Все"
    )
    LaunchedEffect(Unit) { viewModel.openCatalog() }
    LaunchedEffect(index, list.items.size) {
        if (current != null) {
            grid.animateScrollToItem(index / 6 * 6)
            if (index >= list.items.size - 12 && !list.failed) viewModel.loadMore()
        }
    }
    Box(Modifier.fillMaxSize()) {
        PosterBackdrop { current?.posterUrl }
        LazyVerticalGrid(
            columns = GridCells.Fixed(6), state = grid,
            modifier = Modifier.fillMaxSize().padding(horizontal = 70.dp)
                .remoteButton(!panel && focus == 2, {
                    when (it) {
                        Key.DirectionLeft -> if (index % 6 != 0) index--
                        Key.DirectionRight -> if (index % 6 < 5 && index < list.items.lastIndex) index++
                        Key.DirectionDown -> if (index + 6 < list.items.size) index += 6
                        Key.DirectionUp -> if (index < 6) focus = 1 else index -= 6
                        else -> return@remoteButton false
                    }
                    true
                }) { if (current != null) open(current) else viewModel.loadMore() },
            userScrollEnabled = false,
            contentPadding = PaddingValues(top = 178.dp, bottom = 178.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            itemsIndexed(list.items, key = { _, item -> "${item.source}:${item.id}" }) { i, item ->
                val selected = index == i && focus == 2 && !panel
                PosterCard(item, selected, Modifier.fillMaxWidth().height(185.dp), dim = !selected, zoom = 1.18f)
            }
        }
        if (index < 6) {
            SearchOrb(Modifier.offset(56.dp, 31.dp).remoteButton(focus == 0, {
                if (it == Key.DirectionDown) { focus = 1; true } else false
            }, search), focus == 0)
            Box(Modifier.align(Alignment.TopEnd).padding(56.dp, 28.dp)) { PageTitle("Каталог") }
            Row(Modifier.offset(54.dp, 104.dp)) {
                labels.forEachIndexed { i, label ->
                    val active = focus == 1 && control == i && !panel
                    Box(Modifier.height(48.dp).widthIn(min = 92.dp)
                        .background(if (active) Color.White else Color.Transparent, RoundedCornerShape(4.dp))
                        .remoteButton(active, {
                            when (it) {
                                Key.DirectionLeft -> control = (i - 1).coerceAtLeast(0)
                                Key.DirectionRight -> control = (i + 1).coerceAtMost(labels.lastIndex)
                                Key.DirectionDown -> focus = 2
                                Key.DirectionUp -> focus = 0
                                else -> return@remoteButton false
                            }
                            true
                        }) { panel = true }.padding(horizontal = 16.dp),
                        contentAlignment = Alignment.Center) {
                        Text(label, color = if (active) Color.Black else primaryText,
                            fontSize = 14.sp, fontWeight = FontWeight.Medium)
                    }
                }
            }
        }
        Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(140.dp)
            .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(.77f))))) {
            if (current != null) CardCaption(current, Modifier.offset(y = 57.dp).padding(horizontal = 78.dp))
        }
        if (list.items.isEmpty()) {
            if (list.loading) CircularProgressIndicator(Modifier.align(Alignment.Center))
            else Text(if (list.failed) "Не удалось загрузить каталог. OK — повторить" else "Ничего не найдено",
                Modifier.align(Alignment.Center), fontSize = 20.sp)
        }
        if (panel) {
            val years = (Year.now().value + 1 downTo 1960).toList()
            val options = when (control) {
                0 -> listOf("Все годы") + years.map(Int::toString)
                1 -> listOf("Все сезоны") + seasons.values
                2 -> listOf("Все жанры") + genres.map { it.name }
                3 -> listOf("По популярности", "По новизне")
                else -> listOf("Все", "Только завершенные")
            }
            ChoicePanel(options, options.indexOf(labels[control]).coerceAtLeast(0), { panel = false },
                listOf("Год", "Сезон", "Жанр", "Сортировка", "Статус")[control]) { i ->
                val updated = when (control) {
                    0 -> filter.copy(year = years.getOrNull(i - 1))
                    1 -> filter.copy(season = seasons.keys.elementAtOrNull(i - 1))
                    2 -> filter.copy(genre = genres.getOrNull(i - 1)?.id)
                    3 -> filter.copy(popular = i == 0)
                    else -> filter.copy(completed = i == 1)
                }
                panel = false
                if (updated != filter) {
                    index = 0
                    viewModel.applyFilter(updated)
                }
            }
        }
    }
}

@Composable
internal fun ChoicePanel(
    options: List<String>, initial: Int, close: () -> Unit,
    title: String = "", showSelection: Boolean = true, checkedIndex: Int = initial, choose: (Int) -> Unit
) {
    if (options.isEmpty()) {
        LaunchedEffect(Unit) { close() }
        return
    }
    val start = initial.coerceIn(options.indices)
    var selected by rememberSaveable(title) { mutableIntStateOf(start) }
    val cursor = selected.coerceIn(options.indices)
    val scroll = rememberLazyListState(start)
    BackHandler { close() }
    LaunchedEffect(cursor, options.size) { scroll.animateScrollToItem(cursor) }
    Box(Modifier.fillMaxSize().background(Brush.horizontalGradient(
        listOf(Color.Black.copy(.25f), Color.Black.copy(.66f))
    ))) {
        Column(Modifier.align(Alignment.CenterEnd).fillMaxHeight().width(368.dp)
            .background(SmotriTheme.surface).padding(horizontal = 24.dp)
            .remoteButton(true, {
                when (it) {
                    Key.DirectionUp -> selected = (cursor - 1).coerceAtLeast(0)
                    Key.DirectionDown -> selected = (cursor + 1).coerceAtMost(options.lastIndex)
                    Key.DirectionLeft -> close()
                    else -> return@remoteButton it == Key.DirectionRight
                }
                true
            }) { choose(cursor) }) {
            if (title.isNotBlank()) {
                Row(Modifier.fillMaxWidth().height(90.dp).padding(horizontal = 12.dp).padding(top = 12.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Text(title, Modifier.weight(1f), fontSize = 23.sp, fontWeight = FontWeight.Light,
                        maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                    if (options.size > 6) Text("${cursor + 1} / ${options.size}", fontSize = 14.sp, color = SmotriTheme.muted)
                }
            }
            LazyColumn(state = scroll, userScrollEnabled = false,
                contentPadding = PaddingValues(top = if (title.isBlank()) 190.dp else 100.dp, bottom = 306.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.fillMaxSize()) {
                itemsIndexed(options) { i, label ->
                    val focused = cursor == i
                    Row(Modifier.fillMaxWidth().height(44.dp)
                        .background(if (focused) Color(0xFF686868) else Color.Transparent, RoundedCornerShape(4.dp))
                        .padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                        if (showSelection) {
                            androidx.compose.foundation.Canvas(Modifier.size(16.dp)) {
                                drawCircle(if (i == checkedIndex) Color.White else Color.White.copy(.65f),
                                    radius = 6.dp.toPx(), style = androidx.compose.ui.graphics.drawscope.Stroke(1.6.dp.toPx()))
                                if (i == checkedIndex) drawCircle(Color.White, radius = 3.dp.toPx())
                            }
                            Spacer(Modifier.width(14.dp))
                        }
                        Text(label, fontFamily = condensed, fontSize = 16.sp, lineHeight = 19.sp,
                            color = if (focused || i == checkedIndex && showSelection) Color.White else Color.White.copy(.8f),
                            maxLines = 2, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
}
