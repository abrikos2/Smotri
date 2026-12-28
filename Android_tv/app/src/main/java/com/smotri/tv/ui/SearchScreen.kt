package com.smotri.tv.ui

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.speech.RecognizerIntent
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.smotri.tv.model.TitleCardItem
import com.smotri.tv.viewmodel.MainViewModel

@Composable
internal fun SearchScreen(viewModel: MainViewModel, open: (TitleCardItem) -> Unit) {
    var query by rememberSaveable { mutableStateOf("") }
    var target by rememberSaveable { mutableIntStateOf(1) }
    val field = remember { FocusRequester() }
    val context = LocalContext.current
    val keyboard = LocalSoftwareKeyboardController.current
    val recommendations by viewModel.recommended.collectAsState()
    val results by viewModel.search.collectAsState()
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        if (it.resultCode == Activity.RESULT_OK) {
            query = it.data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull().orEmpty()
            target = 2
        }
    }
    var retry by remember { mutableIntStateOf(0) }
    var highlight by remember(query) { mutableStateOf<TitleCardItem?>(null) }
    LaunchedEffect(query, retry) { viewModel.searchFor(query) }
    LaunchedEffect(target) {
        if (target == 1) field.requestFocus() else keyboard?.hide()
    }
    Box(Modifier.fillMaxSize()) {
        PosterBackdrop { highlight?.posterUrl }
        Box(Modifier.offset(56.dp, 31.dp).size(52.dp).scale(if (target == 0) 1.2f else 1f)
            .shadow(8.dp, CircleShape).background(primaryText, CircleShape)
            .semantics { contentDescription = "Голосовой поиск" }
            .remoteButton(target == 0, {
                when (it) {
                    Key.DirectionRight -> target = 1
                    Key.DirectionDown -> target = 2
                    else -> return@remoteButton false
                }
                true
            }) {
                try {
                    launcher.launch(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                        .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                        .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "ru-RU"))
                } catch (_: ActivityNotFoundException) {
                    Toast.makeText(context, "Голосовой поиск недоступен на устройстве", Toast.LENGTH_SHORT).show()
                    target = 1
                }
            }, contentAlignment = Alignment.Center) {
            Canvas(Modifier.size(26.dp, 30.dp)) {
                val ink = Color.DarkGray
                val stroke = 2.5.dp.toPx()
                drawRoundRect(ink, Offset(9.dp.toPx(), 1.dp.toPx()), Size(8.dp.toPx(), 16.dp.toPx()),
                    CornerRadius(5.dp.toPx()), Stroke(stroke))
                drawArc(ink, 0f, 180f, false, Offset(4.dp.toPx(), 4.dp.toPx()),
                    Size(18.dp.toPx(), 18.dp.toPx()), style = Stroke(stroke))
                drawLine(ink, Offset(center.x, 22.dp.toPx()), Offset(center.x, 29.dp.toPx()), stroke)
            }
        }
        BasicTextField(
            value = query, onValueChange = { query = it }, singleLine = true,
            textStyle = TextStyle(fontSize = 18.sp, color = Color.Black),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { target = 2 }),
            modifier = Modifier.offset(178.dp, 29.dp).size(600.dp, 56.dp)
                .focusRequester(field).onFocusChanged { if (it.isFocused) target = 1 }
                .arrows {
                    when {
                        it == Key.DirectionDown -> { target = 2; true }
                        it == Key.DirectionLeft && query.isEmpty() -> { target = 0; true }
                        else -> false
                    }
                }
                .background(Color.White.copy(if (target == 1) 1f else .65f), RoundedCornerShape(2.dp))
                .border(2.dp, if (target == 1) Color.White else Color.Transparent)
                .padding(horizontal = 24.dp),
            decorationBox = { inner ->
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.CenterStart) {
                    if (query.isEmpty()) Text("Поиск аниме", fontSize = 18.sp, color = Color.Gray)
                    inner()
                }
            }
        )
        val searching = query.trim().length >= 3
        key(query) {
            PosterRail(if (!searching) "Рекомендации" else "Результаты поиска",
                if (!searching) recommendations else results, Modifier.offset(y = 123.dp),
                true, target == 2, false, { highlight = it }, open,
                { if (!searching) viewModel.refresh() else retry++ }) {
                if (it == Key.DirectionUp) { target = 1; true } else it == Key.DirectionLeft
            }
        }
        val warning = if (!searching && query.isNotBlank()) "Введите не менее трёх символов"
            else if (searching) results.warning else null
        warning?.let {
            Text(it, Modifier.align(Alignment.BottomStart).padding(start = 56.dp, bottom = 38.dp),
                fontSize = 14.sp, color = primaryText.copy(.7f))
        }
    }
}
