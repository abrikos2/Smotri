package com.smotri.tv.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.*
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.model.PlaybackPriorities
import com.smotri.tv.ui.theme.SmotriTheme
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

internal data class Setting(val label: String, val hint: String = "", val select: () -> Unit)

private val aspectLabels = listOf("По размеру", "Обрезать", "Растянуть")

@Composable
internal fun GuidedPage(
    title: String, explanation: String, rows: List<Setting>, back: () -> Unit, enabled: Boolean = true,
    extra: (@Composable () -> Unit)? = null, initial: Int = 0
) {
    var position by remember(title) { mutableIntStateOf(initial) }
    val cursor = position.coerceAtMost(rows.lastIndex)
    val scroll = rememberLazyListState()
    BackHandler { back() }
    LaunchedEffect(cursor, title) { if (cursor >= 0) scroll.animateScrollToItem(cursor) }
    Box(Modifier.fillMaxSize().background(SmotriTheme.surface)) {
        Column(Modifier.offset(56.dp, if (extra == null) 180.dp else 82.dp).width(466.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text(title, fontSize = 36.sp, fontWeight = FontWeight.Light, lineHeight = 42.sp)
            Text(explanation, fontSize = 15.sp, lineHeight = 21.sp, color = SmotriTheme.muted)
            extra?.invoke()
        }
        LazyColumn(
            state = scroll, userScrollEnabled = false,
            contentPadding = PaddingValues(top = 187.dp, bottom = 308.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.align(Alignment.CenterEnd).fillMaxHeight().width(368.dp)
                .padding(end = 34.dp).remoteButton(enabled, {
                    when (it) {
                        Key.DirectionLeft -> back()
                        Key.DirectionUp -> position = (position - 1).coerceAtLeast(0)
                        Key.DirectionDown -> position = (position + 1).coerceAtMost(rows.lastIndex)
                        else -> return@remoteButton it == Key.DirectionRight
                    }
                    true
                }) { if (enabled) rows.getOrNull(position.coerceAtMost(rows.lastIndex))?.select?.invoke() }
        ) {
            itemsIndexed(rows) { i, row ->
                Column(Modifier.fillMaxWidth().heightIn(min = 46.dp)
                    .background(if (cursor == i && enabled) Color(0xFF686868) else Color.Transparent, RoundedCornerShape(3.dp))
                    .padding(horizontal = 16.dp, vertical = 10.dp), verticalArrangement = Arrangement.Center) {
                    Text(row.label, fontSize = 16.sp, lineHeight = 20.sp, fontFamily = condensed)
                    if (row.hint.isNotBlank()) Text(row.hint, color = primaryText.copy(.7f),
                        fontSize = 13.sp, lineHeight = 17.sp, maxLines = 2)
                }
            }
        }
    }
}

@Composable
internal fun TextEntry(title: String, hidden: Boolean, back: () -> Unit, submit: (String) -> Unit) {
    var text by remember(title) { mutableStateOf("") }
    val focus = remember { FocusRequester() }
    val confirm = { if (text.isNotBlank()) submit(text) }
    var editing by remember(title) { mutableStateOf(true) }
    LaunchedEffect(editing, title) { if (editing) focus.requestFocus() }
    BackHandler { back() }
    Box(Modifier.fillMaxSize().background(SmotriTheme.surface)) {
        Column(Modifier.offset(56.dp, 130.dp).width(466.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text(title, fontSize = 36.sp, lineHeight = 42.sp, fontWeight = FontWeight.Light)
            BasicTextField(
                value = text, onValueChange = { if (it.length <= 2048) text = it }, singleLine = true,
                modifier = Modifier.fillMaxWidth().height(52.dp).focusRequester(focus).arrows {
                    if (it == Key.DirectionDown) { editing = false; true } else false
                }.background(Color.White.copy(if (editing) 1f else .65f), RoundedCornerShape(3.dp)).padding(14.dp),
                textStyle = TextStyle(fontSize = 17.sp, color = Color.Black),
                visualTransformation = if (hidden) PasswordVisualTransformation() else VisualTransformation.None,
                keyboardOptions = KeyboardOptions(
                    keyboardType = if (hidden) KeyboardType.Password else KeyboardType.Text,
                    imeAction = ImeAction.Done, autoCorrectEnabled = false
                ), keyboardActions = KeyboardActions(onDone = { confirm() })
            )
            ActionButton("ГОТОВО", !editing, {
                if (it == Key.DirectionUp) { editing = true; true } else false
            }, confirm)
        }
    }
}

@Composable
fun SettingsScreen(onBack: () -> Unit, onCacheCleared: () -> Unit) {
    val next by AppDataStore.autoNextEpisode.collectAsState(true)
    val skip by AppDataStore.autoSkipSegments.collectAsState(false)
    val speed by AppDataStore.playbackSpeed.collectAsState(1f)
    val aspect by AppDataStore.aspect.collectAsState(0)
    val key by AppDataStore.yummyAppKey.collectAsState(null)
    val priority by AppDataStore.priorities.collectAsState(PlaybackPriorities())
    var panel by remember { mutableStateOf("") }
    var status by remember { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    val close = { panel = "" }
    fun save(block: suspend () -> String) {
        close()
        scope.launch {
            status = try { block() } catch (e: CancellationException) { throw e }
            catch (_: Exception) { "Не удалось сохранить изменения" }
        }
    }
    fun summary(items: List<String>) = items.joinToString("  ›  ").ifBlank { "Автоматически" }
    fun flag(b: Boolean) = if (b) "Включено" else "Выключено"
    GuidedPage("Настройки", status.ifBlank { "Воспроизведение, доступ к каталогу и кэш приложения" }, listOf(
        Setting("Следующая серия автоматически", flag(next)) { AppDataStore.saveAutoNextEpisode(!next) },
        Setting("Пропуск опенинга и эндинга", flag(skip)) { AppDataStore.saveAutoSkipSegments(!skip) },
        Setting("Скорость воспроизведения", speed.speedLabel) { panel = "speed" },
        Setting("Приоритет озвучек", summary(priority.voices)) { panel = "voices" },
        Setting("Приоритет плееров", summary(priority.players)) { panel = "players" },
        Setting("Формат кадра", aspectLabels[aspect]) { panel = "aspect" },
        Setting("Ключ приложения YummyAnime", if (key == null || key == AppDataStore.YUMMY_PUBLIC_KEY) "Встроенный" else "Свой") { panel = "key" },
        Setting("Очистить кэш", "Постеры, каталог и данные плеера") { panel = "clear" }
    ), onBack, panel.isEmpty())
    when (panel) {
        "voices", "players" -> PriorityEditor(panel == "voices", priority, close)
        "aspect" -> ChoicePanel(aspectLabels, aspect, close, "Формат кадра") {
            AppDataStore.saveAspect(it)
            close()
        }
        "speed" -> ChoicePanel(SmotriTheme.speeds.map { it.speedLabel }, SmotriTheme.speeds.indexOf(speed), close, "Скорость") {
            AppDataStore.savePlaybackSpeed(SmotriTheme.speeds[it])
            close()
        }
        "clear" -> ChoicePanel(listOf("Отмена", "Очистить кэш"), 0, close, "Очистить кэш", false) {
            if (it == 1) save { AppDataStore.clearCache(); clearSwatches(); onCacheCleared(); "Кэш очищен. История, закладки и аккаунты сохранены." } else close()
        }
        "key" -> ChoicePanel(if (key == null || key == AppDataStore.YUMMY_PUBLIC_KEY) listOf("Ввести свой ключ") else listOf("Заменить ключ", "Вернуть встроенный ключ"), 0, close, "YummyAnime", false) {
            panel = if (it == 0) "edit" else "remove"
        }
        "remove" -> ChoicePanel(listOf("Отмена", "Вернуть встроенный ключ и выйти из аккаунта"), 0, close, "Удалить ключ", false) {
            if (it == 1) save { AppDataStore.saveYummyAppKey(null); "Восстановлен встроенный ключ" } else close()
        }
        "edit" -> TextEntry("Ключ приложения YummyAnime", true, close) { value ->
            save { com.smotri.tv.network.signIn(com.smotri.tv.network.LoginForm("", "key", key = value)) }
        }
    }
}
