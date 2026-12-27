package com.smotri.tv.ui

import androidx.compose.runtime.*
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.model.PlaybackPriorities
import com.smotri.tv.model.dubbingDisplayName
import com.smotri.tv.model.dubbingIdentity
import com.smotri.tv.model.normalizedPlayerName

private enum class PriorityAction { NONE, ADD, ENTER, EDIT, RESET }

private val initialStudios = listOf("AniLiberty", "AniDUB", "AniStar", "Animedia", "SHIZA Project",
    "Studio Band", "СВ-Дубль", "Reanimedia", "Persona99", "Get Smart Group")
private val availablePlayers = listOf("AniLiberty", "AniBoom", "CVH", "Kodik")

@Composable
internal fun PriorityEditor(voices: Boolean, current: PlaybackPriorities, close: () -> Unit) {
    val known by AppDataStore.knownStudios.collectAsState(emptyList())
    val selected = if (voices) current.voices else current.players
    val choices = remember(voices, known, selected) {
        if (voices) {
            val seen = selected.mapNotNull(::dubbingIdentity).toMutableSet()
            (known + initialStudios).map(::dubbingDisplayName)
                .filter { name -> dubbingIdentity(name)?.let(seen::add) == true }
                .sortedWith(String.CASE_INSENSITIVE_ORDER)
        } else availablePlayers - selected.map(::normalizedPlayerName).toSet()
    }
    val headline = if (voices) "Приоритет озвучек" else "Приоритет плееров"
    var action by remember { mutableStateOf(PriorityAction.NONE) }
    var editing by remember { mutableStateOf("") }
    var hint by remember { mutableStateOf("") }
    val dismiss = { action = PriorityAction.NONE }
    fun update(items: List<String>) {
        AppDataStore.savePriorities(if (voices) current.copy(voices = items) else current.copy(players = items))
        hint = ""
        dismiss()
    }
    val rows = buildList {
        selected.forEachIndexed { index, name ->
            add(Setting("${index + 1}.   $name", "Переместить или убрать") {
                editing = name
                action = PriorityAction.EDIT
            })
        }
        if (choices.isNotEmpty()) {
            add(Setting(if (voices) "Добавить озвучку" else "Добавить плеер") { action = PriorityAction.ADD })
        }
        if (voices) add(Setting("Ввести название студии") { action = PriorityAction.ENTER })
        if (selected.isNotEmpty()) add(Setting("Вернуть автоматический выбор") { action = PriorityAction.RESET })
    }
    val explanation = if (voices)
        "Выбирается первая доступная студия в списке. Во время просмотра озвучку можно сменить вручную."
        else "Сначала выбирается озвучка, затем первый доступный плеер из списка."
    GuidedPage(headline, hint.ifBlank {
        if (selected.isEmpty()) "Сейчас выбор автоматический. $explanation" else explanation
    }, rows, close, action == PriorityAction.NONE)
    when (action) {
        PriorityAction.NONE -> Unit
        PriorityAction.ADD -> ChoicePanel(choices, 0, dismiss, if (voices) "Озвучки" else "Плееры", false) {
            update(selected + choices[it])
        }
        PriorityAction.ENTER -> TextEntry("Название студии", false, dismiss) { raw ->
            val name = dubbingDisplayName(raw)
            val id = dubbingIdentity(name)
            when {
                id.isNullOrEmpty() || name.length > 80 -> hint = "Введите название студии длиной до 80 символов."
                id in selected.mapNotNull(::dubbingIdentity) -> hint = "Эта студия уже есть в списке."
                else -> update(selected + name)
            }
            dismiss()
        }
        PriorityAction.RESET -> ChoicePanel(listOf("Отмена", "Очистить список"), 0, dismiss, headline, false) {
            if (it == 1) update(emptyList()) else dismiss()
        }
        PriorityAction.EDIT -> {
            val index = selected.indexOf(editing)
            val moves = buildList {
                if (index > 1) add("В начало списка" to 0)
                if (index > 0) add("Поднять" to index - 1)
                if (index in 0 until selected.lastIndex) add("Опустить" to index + 1)
                add("Убрать из списка" to -1)
            }
            ChoicePanel(moves.map { it.first }, 0, dismiss, editing, false) { i ->
                if (index < 0) dismiss() else update(selected.toMutableList().apply {
                    removeAt(index)
                    val target = moves[i].second
                    if (target >= 0) add(target, editing)
                })
            }
        }
    }
}
