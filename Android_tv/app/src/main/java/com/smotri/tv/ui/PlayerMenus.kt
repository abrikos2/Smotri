package com.smotri.tv.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.model.*
import com.smotri.tv.ui.theme.SmotriTheme
import com.smotri.tv.viewmodel.PlayerState

internal enum class EndAction(val caption: String) {
    REPLAY("Начать серию заново"), NEXT("Включить следующую серию"),
    FIRST("Начать с первой серии"), EXIT("Закрыть плеер")
}

internal data class PlayerChoice(
    val title: String, val hint: String? = null, val icon: Int? = null, val id: String = title
)
internal val WatchProgress.progressHint: String?
    get() = when {
        completed -> "Просмотрено"
        resumeMs < 1_000 -> null
        else -> "Остановлена на ${clock(resumeMs).padStart(5, '0')}"
    }

internal fun List<PlaybackOption>.hasAlternativePlayers() =
    distinctBy { Triple(it.voiceKey, it.providerId, it.playerName) }.size > 1

internal data class PlayerPane(val active: Boolean = true, val progress: Float = 1f) {
    @Composable
    fun Surface(width: Dp, content: @Composable () -> Unit) {
        Box(Modifier.fillMaxSize().background(Color.Black.copy(.25f * progress))) {
            Box(Modifier.align(Alignment.CenterEnd).fillMaxHeight().width(width)
                .graphicsLayer { translationX = (1f - progress) * size.width }
                .shadow(8.dp).background(SmotriTheme.surface)
                .focusProperties { canFocus = active }) { content() }
        }
    }
}

/** The side panel shares the selected row position and spacing of the TV transport controls. */
@Composable
internal fun PlayerChoices(
    items: List<PlayerChoice>, initial: Int, close: () -> Unit,
    pane: PlayerPane = PlayerPane(), expand: ((Int) -> Unit)? = null, select: (Int) -> Unit
) {
    if (items.isEmpty()) {
        LaunchedEffect(pane.active) { if (pane.active) close() }
        return
    }
    val start = initial.coerceIn(items.indices)
    var selected by remember { mutableStateOf(items[start].id) }
    val index = items.indexOfFirst { it.id == selected }.takeIf { it >= 0 } ?: start
    val scroll = rememberLazyListState(start)
    BackHandler(pane.active, close)
    LaunchedEffect(index) { scroll.animateScrollToItem(index) }
    pane.Surface(368.dp) {
        LazyColumn(state = scroll, userScrollEnabled = false,
            contentPadding = PaddingValues(start = 24.dp, end = 24.dp, top = 180.5.dp, bottom = 300.5.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxSize()
                .remoteButton(pane.active, { key ->
                    when (key) {
                        Key.DirectionLeft -> close()
                        Key.DirectionRight -> expand?.invoke(index)
                        Key.DirectionDown -> selected = items[(index + 1).coerceAtMost(items.lastIndex)].id
                        Key.DirectionUp -> selected = items[(index - 1).coerceAtLeast(0)].id
                        else -> return@remoteButton false
                    }
                    true
                }) { select(index) }
        ) {
            itemsIndexed(items) { i, item ->
                Row(Modifier.fillMaxWidth().height(59.dp)
                    .background(if (i == index) Color(0xFF686868) else Color.Transparent, RoundedCornerShape(3.dp))
                    .padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (item.icon != null) {
                        Image(painterResource(item.icon), null, Modifier.size(32.dp))
                        Spacer(Modifier.width(4.dp))
                    }
                    Column(Modifier.weight(1f)) {
                        Text(item.title, fontFamily = condensed, fontSize = 14.sp, lineHeight = 19.sp,
                            color = primaryText, maxLines = if (item.hint == null) 2 else 1, overflow = TextOverflow.Ellipsis)
                        item.hint?.let {
                            Text(it, fontFamily = condensed, fontSize = 13.sp, lineHeight = 17.sp,
                                color = primaryText.copy(.7f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }
        }
    }
}

@Composable
internal fun PlayerMenus(
    media: PlayerState,
    panel: PlayerPanel,
    setPanel: (PlayerPanel) -> Unit,
    speed: Float,
    selectedHeight: Int?,
    adaptive: List<Int>,
    onVariant: (PlaybackOption) -> Unit,
    onHeight: (Int?) -> Unit,
    onEpisode: (Double) -> Unit,
    onTestVoices: (() -> Unit)? = null,
    onEndAction: (EndAction) -> Unit = {}
) {
    val open = panel != PlayerPanel.NONE
    val progress by animateFloatAsState(if (open) 1f else 0f, tween(if (open) 200 else 160),
        label = "player side panel")
    if (!open && progress == 0f) return
    // Keep the previous panel for the last frames, but immediately return focus to the player.
    var lastPanel by remember { mutableStateOf(panel) }
    if (open) SideEffect { lastPanel = panel }
    val shown = if (open) panel else lastPanel
    val pane = PlayerPane(open, progress)
    val close = { setPanel(PlayerPanel.NONE) }
    val option = media.option
    var voiceKey by remember(media.episodeNumber, option?.id) { mutableStateOf(option?.voiceKey) }
    var fromQuality by remember { mutableStateOf(false) }
    var brokenVisible by remember { mutableStateOf(false) }
    val studios = remember(media.options, media.failed, media.voiceTestResults, option?.id) {
        playbackVoiceGroups(media.options).map {
            it.availability(option?.id, media.failed, media.voiceTestResults)
        }
    }
    fun openVoices() {
        fromQuality = true
        setPanel(PlayerPanel.VOICE)
    }
    fun choose(variant: PlaybackOption) {
        close()
        if (variant.id != option?.id || media.error != null) onVariant(variant)
    }
    key(shown) {
        when (shown) {
            PlayerPanel.NONE -> Unit
            PlayerPanel.END -> {
                val actions = buildList {
                    add(EndAction.REPLAY)
                    if (media.episodeNumbers.any { it > media.episodeNumber }) {
                        add(EndAction.NEXT)
                    } else {
                        if (media.episodeNumbers.size > 1) add(EndAction.FIRST)
                        add(EndAction.EXIT)
                    }
                }
                PlayerChoices(actions.map { PlayerChoice(it.caption) }, 0, close, pane) { index ->
                    close()
                    onEndAction(actions[index])
                }
            }
            PlayerPanel.EPISODES -> {
                val episodes = media.episodeNumbers
                PlayerChoices(episodes.map { number ->
                    PlayerChoice("Серия ${number.episodeLabel()}", media.episodeProgress[number]?.progressHint)
                }, episodes.indexOf(media.episodeNumber), close, pane) { index ->
                    close()
                    if (episodes[index] != media.episodeNumber || media.error != null) onEpisode(episodes[index])
                }
            }
            PlayerPanel.SPEED -> PlayerChoices(
                SmotriTheme.speeds.map { PlayerChoice(if (it == 1f) "Нормальная" else "${it}x") },
                SmotriTheme.speeds.indexOf(speed), close, pane
            ) {
                AppDataStore.savePlaybackSpeed(SmotriTheme.speeds[it])
                close()
            }
            PlayerPanel.QUALITY -> {
                val fixed = option?.qualitiesIn(media.options).orEmpty().sortedBy { it.quality }
                val heights = if (fixed.isNotEmpty()) fixed.map { it.quality } else listOf(null) + adaptive.sorted()
                val choices = heights.map { value ->
                    PlayerChoice(value?.let { "${it}p" } ?: "Авто", icon = value?.let(::qualityIcon))
                }
                val voice = if (media.options.hasAlternativePlayers())
                    listOf(PlayerChoice("Озвучка", option?.studio?.let { "$it  ›" })) else emptyList()
                val initial = if (fixed.isNotEmpty()) fixed.indexOfFirst { it.id == option?.id }
                    else heights.indexOf(selectedHeight)
                PlayerChoices(choices + voice, initial, close, pane, { index ->
                    if (index == choices.size) openVoices()
                }) { index ->
                    when {
                        index == choices.size -> openVoices()
                        fixed.isNotEmpty() -> choose(fixed[index])
                        else -> {
                            onHeight(heights[index])
                            close()
                        }
                    }
                }
            }
            PlayerPanel.VOICE -> {
                val rows = buildList {
                    if (onTestVoices != null) {
                        val hint = if (media.voiceTesting) "Проверка…" else null
                        add(VoiceAction(PlayerChoice("Тест всех озвучек", hint, id = "test")) {
                            if (!media.voiceTesting) onTestVoices()
                        })
                    }
                    studios.filter { it.playable.isNotEmpty() }.forEach { studio ->
                        val group = studio.group
                        val hint = when {
                            studio.players.size > 1 && studio.players.any { it.available == null } ->
                                if (media.voiceTesting) "Проверка…  ›" else "Выбрать плеер  ›"
                            studio.players.size > 1 -> "${studio.working} из ${studio.players.size} доступны  ›"
                            studio.playable.single().available == null && media.voiceTesting -> "Проверка…"
                            else -> null
                        }
                        val expand: (() -> Unit)? = if (studio.players.size <= 1) null else ({
                            voiceKey = group.id
                            setPanel(PlayerPanel.PLAYER)
                        })
                        add(VoiceAction(PlayerChoice(group.name, hint, id = "voice:${group.id}"), expand) {
                            if (expand != null) expand() else choose(studio.playable.single().option)
                        })
                    }
                    val unavailable = studios.flatMap { it.failed }
                    if (unavailable.isNotEmpty()) {
                        val caption = if (brokenVisible) "Скрыть недоступные" else "Показать недоступные (${unavailable.size})"
                        val toggle = { brokenVisible = !brokenVisible }
                        add(VoiceAction(PlayerChoice(caption, id = "toggle"), toggle, toggle))
                        if (brokenVisible) unavailable.forEach { item ->
                            val failed = item.option
                            add(VoiceAction(PlayerChoice("${failed.studio} · ${failed.playerName}",
                                "Недоступно · Повторить попытку", id = "failed:${failed.id}")) { choose(failed) })
                        }
                    }
                }
                val start = rows.indexOfFirst { it.item.id == "voice:$voiceKey" }.coerceAtLeast(0)
                val back = { if (fromQuality) setPanel(PlayerPanel.QUALITY) else close() }
                PlayerChoices(rows.map { it.item }, start, back, pane, { rows[it].expand?.invoke() }) {
                    rows[it].select()
                }
            }
            PlayerPanel.PLAYER -> {
                val players = studios.firstOrNull { it.group.id == voiceKey }?.players.orEmpty()
                val items = players.map { item ->
                    val player = item.option
                    val hint = when {
                        item.available == false -> "Недоступно · Повторить попытку"
                        item.available == null && media.voiceTesting -> "Проверка…"
                        player.providerId != player.playerName -> player.providerId
                        else -> null
                    }
                    PlayerChoice(player.playerName, hint, id = "${player.providerId}:${player.playerName}:${player.engine}")
                }
                PlayerChoices(items, players.indexOfFirst { it.option.id == option?.id },
                    { setPanel(PlayerPanel.VOICE) }, pane) { choose(players[it].option) }
            }
        }
    }
}

private data class VoiceAction(val item: PlayerChoice, val expand: (() -> Unit)? = null, val select: () -> Unit)
