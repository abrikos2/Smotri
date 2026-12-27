package com.smotri.tv.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.db.remoteId
import com.smotri.tv.model.BookmarkCategory
import com.smotri.tv.model.PlaybackProviderID.ANILIBERTY
import com.smotri.tv.model.PlaybackProviderID.ANIMEGO
import com.smotri.tv.model.PlaybackProviderID.YUMMY
import com.smotri.tv.network.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first

private const val DEVICE_PAGE = "https://www.aniliberty.top/auth/otp/link-device"

@Composable
private fun PairingInfo(url: String, code: String, remaining: Int) {
    val bitmap = remember(url) { QrCodeUtils.generateQrCode(url, 320).asImageBitmap() }
    Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
        Image(bitmap, "QR-код для входа", Modifier.size(160.dp))
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("Код входа", fontSize = 16.sp)
            Text(code, fontSize = 32.sp, fontWeight = FontWeight.Medium, letterSpacing = 3.sp)
            Text("Осталось ${remaining / 60}:${(remaining % 60).toString().padStart(2, '0')}", fontSize = 15.sp)
        }
    }
}

@Composable
private fun PhoneLogin(provider: String, hasKey: Boolean, back: () -> Unit, done: (String) -> Unit) {
    val context = LocalContext.current.applicationContext
    val owner = LocalLifecycleOwner.current
    var revision by remember { mutableIntStateOf(0) }
    var url by remember { mutableStateOf("") }
    var pin by remember { mutableStateOf("") }
    var message by remember { mutableStateOf("") }
    var remaining by remember { mutableIntStateOf(PAIRING_SECONDS) }
    LaunchedEffect(revision, owner) {
        owner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            url = ""
            message = ""
            remaining = PAIRING_SECONDS
            try {
                val pairing = PairingSession(provider)
                val server = LocalAuthServer(context.pairingAddress(), pairing, hasKey, { name ->
                    context.assets.open("auth/$name").bufferedReader().use { it.readText() }
                })
                try {
                    val listener = launch(Dispatchers.IO) { server.serve() }
                    pin = pairing.pin
                    url = server.url
                    val timer = launch { while (remaining > 0) { delay(1000); remaining-- } }
                    val result = withTimeoutOrNull(PAIRING_SECONDS * 1000L) { server.result.await() }
                    timer.cancel()
                    listener.cancel()
                    if (result != null && !result.startsWith("Лимит")) done(result)
                    else message = result ?: "Срок действия кода истёк"
                } finally {
                    server.close()
                    url = ""
                }
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { message = "Проверьте подключение ТВ к домашней сети" }
        }
    }
    val ready = url.isNotEmpty()
    GuidedPage("Вход с телефона или ПК", when {
        message.isNotEmpty() -> message
        !ready -> "Подготовка входа…"
        else -> "Подключитесь к той же домашней сети. Отсканируйте QR-код или откройте $url и введите код."
    }, listOf(Setting("Получить новый код") { revision++ }, Setting("Отмена", select = back)), back,
        extra = { if (ready) PairingInfo("$url#$pin", pin, remaining) })
}

@Composable
fun AccountScreen(onBack: () -> Unit) {
    val liberty by AppDataStore.anilibriaToken.collectAsState(null)
    val go by AppDataStore.animeGoSession.collectAsState(null)
    val yummy by AppDataStore.yummyToken.collectAsState(null)
    val key by AppDataStore.yummyAppKey.collectAsState(null)
    val sync by AppDataStore.sync.status.collectAsState()
    val shelf by AppDataStore.bookmarks.collectAsState(emptyList())
    val sessions = linkedMapOf(ANILIBERTY to liberty, ANIMEGO to go, YUMMY to yummy)
    var provider by remember { mutableStateOf("") }
    var page by remember { mutableStateOf("") }
    var rootPosition by remember { mutableIntStateOf(0) }
    var user by remember { mutableStateOf("") }
    var device by remember { mutableStateOf<DeviceCode?>(null) }
    var seconds by remember { mutableIntStateOf(0) }
    var message by remember { mutableStateOf("") }
    var job by remember { mutableStateOf<Job?>(null) }
    val scope = rememberCoroutineScope()
    val back = {
        job?.cancel()
        job = null
        device = null
        message = ""
        when {
            page == "password" -> page = "login"
            page.isNotEmpty() -> { user = ""; page = "" }
            provider.isNotEmpty() -> provider = ""
            else -> onBack()
        }
    }
    fun done(result: String) {
        user = ""
        device = null
        page = ""
        provider = ""
        message = result
    }
    fun run(action: suspend () -> Unit) {
        if (job != null) return
        message = ""
        job = scope.launch(start = CoroutineStart.LAZY) {
            try { action() }
            catch (e: CancellationException) { throw e }
            catch (e: ApiException) {
                message = when {
                    page == "code" && e.code == 401 -> "Устройство ещё не подтверждено"
                    page == "code" && e.code == 404 -> "Получите новый код"
                    e.code in listOf(401, 403, 422) -> "Проверьте данные для входа"
                    else -> "Сервис недоступен (HTTP ${e.code})"
                }
            } catch (_: Exception) { message = "Не удалось выполнить запрос. Проверьте данные и подключение." }
            finally { if (coroutineContext[Job] == job) job = null }
        }
        job?.start()
    }

    fun requestCode() {
        page = "code"
        device = null
        seconds = 0
        run { device = AniLibertyAccount.start() }
    }
    LaunchedEffect(device) {
        val current = device ?: return@LaunchedEffect
        do {
            seconds = ((current.expiresAt - System.currentTimeMillis() + 999) / 1000).toInt().coerceAtLeast(0)
            delay(1000)
        } while (seconds > 0)
    }
    val signedIn = sessions[provider] != null
    val busy = job != null
    val status = if (busy) "Подождите…" else message
    when (page) {
        "login" -> TextEntry("Логин или почта · $provider", false, back) { user = it.trim(); page = "password" }
        "password" -> TextEntry("Пароль · $provider", true, back) { password ->
            page = ""
            run { done(signIn(LoginForm("", provider, user, password))) }
        }
        "key" -> TextEntry("Ключ YummyAnime", true, back) { value ->
            page = ""
            run { message = signIn(LoginForm("", "key", key = value)) }
        }
        "phone" -> PhoneLogin(provider, key != null, back, ::done)
        "export" -> GuidedPage("Отправить избранное", status.ifBlank {
            "Добавить в $provider локальные избранные тайтлы с известным ID сервиса. Остальные списки сохранятся."
        }, listOf(Setting("Отмена", select = back), Setting("Отправить") {
            run {
                AppDataStore.sync.export(provider, AppDataStore.bookmarks.first())
                page = ""
            }
        }), back, !busy)
        "code" -> {
            val current = device?.takeIf { seconds > 0 }
            GuidedPage("Вход по коду", status.ifBlank {
                if (current == null) "Код истёк. Запросите новый."
                else "Откройте $DEVICE_PAGE, введите код и подтвердите вход на телевизоре."
            }, buildList {
                if (current != null) add(Setting("Я подтвердил вход") {
                    run {
                        val value = AniLibertyAccount.finish(current)
                        AppDataStore.saveAniLibertyToken(value)
                        done("AniLiberty · Вход выполнен")
                    }
                })
                add(Setting("Получить новый код") { requestCode() })
                add(Setting("Назад", select = back))
            }, back, !busy, extra = { if (current != null) PairingInfo(DEVICE_PAGE, current.code, seconds) })
        }
        else -> {
            val title = provider.ifBlank { "Профиль" }
            val candidates = shelf.filter { it.savedAt > 0 && it.category == BookmarkCategory.FAVORITES }
                .mapNotNull { it.remoteId(provider) }.toSet()
            val alreadySent = shelf.filter { it.savedAt == 0L && it.category == BookmarkCategory.FAVORITES }
                .mapNotNull { it.remoteId(provider) }.toSet()
            val count = (candidates - alreadySent).size
            val explanation = status.ifBlank {
                when {
                    provider.isEmpty() -> "Выберите сервис или войдите с телефона или компьютера"
                    signedIn && provider == ANIMEGO -> "Вход выполнен. Доступна история просмотра AnimeGo."
                    signedIn -> "Вход выполнен. Избранное и история доступны в разделе «Я смотрю»."
                    provider == YUMMY && key == null -> "Укажите ключ приложения на ТВ или передайте его с телефона."
                    else -> "Пароль используется только для входа и не сохраняется."
                }
            }
            val rows = buildList {
                when {
                    provider.isEmpty() -> {
                        sessions.entries.forEachIndexed { index, (name, value) ->
                            add(Setting(name, if (value != null) "Вход выполнен" else "Войти") {
                                rootPosition = index; provider = name; message = ""
                            })
                        }
                        add(Setting("Войти с телефона или ПК") { rootPosition = 3; page = "phone" })
                    }
                    signedIn -> {
                        if (provider != ANIMEGO) add(Setting("Обновить избранное", sync[provider].orEmpty()) {
                            AppDataStore.sync.refresh(provider)
                        })
                        if (provider != ANIMEGO && count > 0) add(Setting("Отправить локальное избранное", "Тайтлов · $count") { page = "export" })
                        add(Setting("Назад", select = back))
                        add(Setting("Выйти на этом устройстве") {
                            run {
                                when (provider) {
                                    ANILIBERTY -> AppDataStore.saveAniLibertyToken(null)
                                    ANIMEGO -> AppDataStore.saveAnimeGoSession(null)
                                    YUMMY -> AppDataStore.saveYummyToken(null)
                                }
                                done("Вы вышли из $provider")
                            }
                        })
                    }
                    else -> {
                        if (provider == ANILIBERTY) add(Setting("Войти по коду") { requestCode() })
                        add(Setting("Войти с телефона или ПК") { page = "phone" })
                        if (provider == YUMMY && key == null) add(Setting("Ввести ключ на ТВ") { page = "key" })
                        else add(Setting("Ввести логин и пароль на ТВ") { page = "login" })
                        add(Setting("Назад", select = back))
                    }
                }
            }
            GuidedPage(title, explanation, rows, back, !busy, initial = if (provider.isEmpty()) rootPosition else 0)
        }
    }
}
