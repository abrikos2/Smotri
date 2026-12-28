package com.smotri.tv.ui

import androidx.activity.compose.BackHandler
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.smotri.tv.R
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.model.*
import com.smotri.tv.ui.theme.SmotriTheme
import com.smotri.tv.viewmodel.CardList
import com.smotri.tv.viewmodel.MainViewModel

private enum class Area { MENU, CONTENT, SEARCH, CATALOG }
private enum class Page { BROWSE, SEARCH, CATALOG, WEEK }
private val pages = listOf("Главная", "Я смотрю", "Профиль")
private val weekdays = listOf("Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье")
private val scheduleLink = TitleCardItem("week", "Открыть полное расписание", null, null, "schedule")

@Composable
fun MainScreen(
    onNavigateToDetail: (String, String) -> Unit,
    onNavigateToSettings: () -> Unit,
    onAccount: () -> Unit,
    viewModel: MainViewModel,
    history: List<WatchProgress> = emptyList()
) {
    var page by rememberSaveable { mutableStateOf(Page.BROWSE) }
    var returnPage by rememberSaveable { mutableStateOf(Page.BROWSE) }
    val state = rememberSaveableStateHolder()
    val open: (TitleCardItem) -> Unit = { item ->
        when (item.source) {
            "schedule" -> { viewModel.loadWeek(); page = Page.WEEK }
            else -> onNavigateToDetail(item.id, item.source)
        }
    }
    val search = { returnPage = page; page = Page.SEARCH }
    BackHandler(page != Page.BROWSE) {
        page = if (page == Page.SEARCH) returnPage else Page.BROWSE
    }
    state.SaveableStateProvider(page.name) {
        when (page) {
            Page.BROWSE -> Browse(viewModel, history, open, onNavigateToSettings, onAccount, search) {
                page = Page.CATALOG
            }
            Page.SEARCH -> SearchScreen(viewModel, open)
            Page.CATALOG -> CatalogScreen(viewModel, open, search)
            Page.WEEK -> ScheduleScreen(viewModel, open)
        }
    }
}

@Composable
private fun Browse(
    viewModel: MainViewModel, history: List<WatchProgress>,
    open: (TitleCardItem) -> Unit, settings: () -> Unit, account: () -> Unit, search: () -> Unit, catalog: () -> Unit
) {
    val latest by viewModel.latest.collectAsState()
    val today by viewModel.today.collectAsState()
    val recommended by viewModel.recommended.collectAsState()
    val saved by AppDataStore.bookmarks.collectAsState(emptyList())
    val visits by AppDataStore.visits.collectAsState(emptyList())
    val covers = remember(history, visits, saved, latest, recommended, today) {
        LibertyCovers(latest.items + today.items + recommended.items + saved.map { it.card } +
            visits.map { it.card } + history.map { it.card() })
    }
    val recent = remember(history, visits) { visits.recentCards(history) }
    val continuing = remember(history) { history.continueWatchingCards() }
    val token by AppDataStore.anilibriaToken.collectAsState(null)
    val yummyKey by AppDataStore.yummyAppKey.collectAsState(null)
    val yummyToken by AppDataStore.yummyToken.collectAsState(null)
    val goSession by AppDataStore.animeGoSession.collectAsState(null)
    LaunchedEffect(token, yummyKey, yummyToken, goSession) {
        token?.let { launch { viewModel.importLiberty(it) } }
        val key = yummyKey
        if (key != null) yummyToken?.let { launch { viewModel.importYummy(key, it) } }
        goSession?.let { launch { viewModel.importGo(it) } }
    }
    var selectedPage by rememberSaveable { mutableIntStateOf(0) }
    val owner = LocalLifecycleOwner.current
    LaunchedEffect(owner, token, yummyToken, selectedPage == 1) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            do {
                if (token != null) AppDataStore.sync.refresh(PlaybackProviderID.ANILIBERTY)
                if (yummyToken != null) AppDataStore.sync.refresh(PlaybackProviderID.YUMMY)
                if (selectedPage != 1) break
                delay(60_000)
            } while (true)
        }
    }
    var row by rememberSaveable { mutableIntStateOf(0) }
    var area by rememberSaveable { mutableStateOf(Area.MENU) }
    var compact by rememberSaveable { mutableStateOf(true) }
    val rows = buildList {
        if (selectedPage == 0) {
            add("Самое актуальное" to latest)
            val schedule = if (today.loading && today.items.isEmpty() || today.failed) today
                else today.copy(items = today.items + scheduleLink)
            add("Ожидается сегодня" to schedule)
        } else if (selectedPage == 1) {
            if (continuing.isNotEmpty()) add("Продолжить просмотр" to CardList(continuing, false))
            if (recent.isNotEmpty()) add("История" to CardList(recent, false))
            val favorites = remember(saved) { favoriteShelf(saved.map { it.card }) }
            if (favorites.isNotEmpty()) add("Избранное" to CardList(favorites, false))
            add("Рекомендации" to recommended)
        }
    }
    val activeRow = row.coerceIn(0, rows.lastIndex.coerceAtLeast(0))
    var highlight by remember(selectedPage) { mutableStateOf<TitleCardItem?>(null) }
    val showTop = compact || activeRow == 0
    val menuX by animateDpAsState(if (compact) 16.dp else (-222).dp, label = "menu")
    val inset by animateDpAsState(if (compact) 283.dp else 0.dp, label = "content")
    val showMenu = { compact = true; area = Area.MENU }
    val showContent = { compact = false; area = Area.CONTENT }
    BackHandler(area != Area.MENU) {
        if (compact || area == Area.CONTENT) showMenu() else showContent()
    }
    Box(Modifier.fillMaxSize()) {
        PosterBackdrop { highlight?.posterUrl }
        Box(Modifier.offset { IntOffset(menuX.roundToPx(), 16.dp.roundToPx()) }.width(246.dp).fillMaxHeight()
            .padding(bottom = 32.dp).background(Color.Black.copy(.2f), RoundedCornerShape(8.dp))) {
            if (compact) {
                pages.forEachIndexed { i, label ->
                    val selected = selectedPage == i
                    val focused = area == Area.MENU && selected
                    val y by animateDpAsState((158 + (i - selectedPage) * 48).dp, label = "menu item")
                    Box(Modifier.offset { IntOffset(0, y.roundToPx()) }.height(48.dp).fillMaxWidth().padding(start = 56.dp)
                        .remoteButton(focused, { key ->
                            when (key) {
                                Key.DirectionRight -> showContent()
                                Key.DirectionLeft -> Unit
                                Key.DirectionUp -> if (i == 0) area = Area.SEARCH else { selectedPage--; row = 0 }
                                Key.DirectionDown -> if (i < pages.lastIndex) { selectedPage++; row = 0 }
                                else -> return@remoteButton false
                            }
                            true
                        }) { selectedPage = i; showContent() },
                        contentAlignment = Alignment.CenterStart) {
                        Text(label, fontFamily = condensed, fontSize = if (focused) 24.sp else 20.sp,
                            color = Color.White.copy(if (focused) 1f else .52f))
                    }
                }
            }
        }
        if (selectedPage == 2) {
            var button by rememberSaveable { mutableIntStateOf(0) }
            val labels = listOf(if (token == null && goSession == null && yummyToken == null) "АВТОРИЗОВАТЬСЯ" else "АККАУНТ", "НАСТРОЙКИ")
            labels.forEachIndexed { i, label ->
                if (!compact || i == 0) {
                    val focused = area == Area.CONTENT && button == i
                    Box(Modifier.align(Alignment.Center)
                        .offset { IntOffset(if (compact) 238.dp.roundToPx() else 0, (i * 52).dp.roundToPx()) }
                        .size(200.dp, 36.dp).scale(if (focused) 1.1f else 1f)
                        .background(when {
                            focused -> Color.White
                            i == 0 -> SmotriTheme.accent
                            else -> SmotriTheme.surface
                        }, RoundedCornerShape(4.dp))
                        .remoteButton(focused, {
                            when (it) {
                                Key.DirectionLeft -> { button = 0; showMenu() }
                                Key.DirectionUp -> if (i == 0) area = Area.SEARCH else button = 0
                                Key.DirectionDown -> button = (button + 1).coerceAtMost(1)
                                else -> return@remoteButton it == Key.DirectionRight
                            }
                            true
                        }, { if (i == 0) { account() } else { settings() } }), contentAlignment = Alignment.Center) {
                        Text(label, color = if (focused) Color.Black else Color.White,
                            fontWeight = FontWeight.Medium, fontSize = 14.sp, letterSpacing = 1.sp)
                    }
                }
            }
        }
        rows.forEachIndexed { i, (title, list) ->
            key(title) {
                val active = activeRow == i
                val delta = i - activeRow
                val y by animateDpAsState(when {
                    compact -> (137 + delta * 154 + if (delta > 0) 10 else 0).dp
                    delta < 0 -> (143 + delta * 230 - 26).dp
                    delta > 0 -> (143 + delta * 230 + 98).dp
                    else -> 143.dp
                }, label = "row")
                PosterRail(
                    title, remember(list, covers) { list.copy(items = list.items.map(covers::apply)) }, Modifier.offset { IntOffset(inset.roundToPx(), y.roundToPx()) },
                    active, active && area == Area.CONTENT, compact,
                    { highlight = it }, open, viewModel::refresh
                ) {
                    when (it) {
                        Key.DirectionLeft -> showMenu()
                        Key.DirectionUp -> if (i > 0) row = i - 1 else area = Area.SEARCH
                        Key.DirectionDown -> row = (i + 1).coerceAtMost(rows.lastIndex)
                        else -> return@PosterRail false
                    }
                    true
                }
            }
        }
        if (showTop) {
            if (!compact || selectedPage == 0 || area == Area.SEARCH) {
                SearchOrb(Modifier.offset(56.dp, 31.dp).remoteButton(area == Area.SEARCH, {
                    when (it) {
                        Key.DirectionRight -> area = Area.CATALOG
                        Key.DirectionDown -> if (compact) showMenu() else showContent()
                        else -> return@remoteButton it == Key.DirectionUp || it == Key.DirectionLeft
                    }
                    true
                }, search), area == Area.SEARCH)
            }
            Row(Modifier.align(Alignment.TopEnd).padding(top = 27.dp, end = 56.dp).height(60.dp),
                verticalAlignment = Alignment.CenterVertically) {
                val focused = area == Area.CATALOG
                Box(Modifier.size(104.dp, 36.dp).scale(if (focused) 1.1f else 1f)
                    .background(if (focused) Color.White else Color.Transparent, RoundedCornerShape(24.dp))
                    .border(1.dp, Color.White.copy(.08f), RoundedCornerShape(24.dp))
                    .remoteButton(focused, {
                        when (it) {
                            Key.DirectionLeft -> area = Area.SEARCH
                            Key.DirectionDown -> if (compact) showMenu() else showContent()
                            else -> return@remoteButton it == Key.DirectionRight || it == Key.DirectionUp
                        }
                        true
                    }, catalog), contentAlignment = Alignment.Center) {
                    Text("КАТАЛОГ", fontSize = 14.sp, fontWeight = FontWeight.Medium,
                        letterSpacing = 1.sp, color = if (focused) Color.Black else Color.White)
                }
                Spacer(Modifier.width(40.dp))
                if (compact) Image(painterResource(R.drawable.aniliberty_badge), "AniLiberty",
                    Modifier.size(60.dp), colorFilter = ColorFilter.tint(Color.White))
                else PageTitle(pages[selectedPage])
            }
        }
    }
}

@Composable
private fun ScheduleScreen(viewModel: MainViewModel, open: (TitleCardItem) -> Unit) {
    val week by viewModel.week.collectAsState()
    var selected by rememberSaveable { mutableIntStateOf(0) }
    var highlight by remember { mutableStateOf<TitleCardItem?>(null) }
    val rows = week.orEmpty().entries.toList()
    Box(Modifier.fillMaxSize()) {
        PosterBackdrop { highlight?.posterUrl }
        if (selected == 0) Box(Modifier.align(Alignment.TopEnd).padding(56.dp, 28.dp)) { PageTitle("Расписание") }
        if (rows.isEmpty()) {
            PosterRail("Расписание", CardList(loading = week == null, failed = week != null),
                Modifier.offset(y = 143.dp), true, true, false, {}, open, viewModel::loadWeek) { false }
        }
        rows.forEachIndexed { i, day ->
            val delta = i - selected
            val y by animateDpAsState((143 + delta * 230 + when {
                delta > 0 -> 98
                delta < 0 -> -26
                else -> 0
            }).dp, label = "day")
            PosterRail(weekdays[day.key - 1], CardList(day.value, false), Modifier.offset { IntOffset(0, y.roundToPx()) },
                i == selected, i == selected, false, { highlight = it }, open, viewModel::loadWeek) {
                when (it) {
                    Key.DirectionUp -> selected = (i - 1).coerceAtLeast(0)
                    Key.DirectionDown -> selected = (i + 1).coerceAtMost(rows.lastIndex)
                    else -> return@PosterRail false
                }
                true
            }
        }
    }
}
