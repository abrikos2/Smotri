package com.smotri.tv.network

import android.content.Context
import android.net.ConnectivityManager
import com.iwebpp.crypto.TweetNaclFast
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.model.PlaybackProviderID.ANILIBERTY
import com.smotri.tv.model.PlaybackProviderID.ANIMEGO
import com.smotri.tv.model.PlaybackProviderID.YUMMY
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.serialization.Serializable
import java.io.BufferedInputStream
import java.io.Closeable
import java.net.*
import java.security.SecureRandom
import java.util.Base64
import java.util.Collections

internal const val PAIRING_SECONDS = 300

@Serializable
internal class LoginForm(
    val pin: String, val provider: String, val login: String = "",
    val password: String = "", val key: String = ""
)

internal suspend fun signIn(form: LoginForm): String {
    val name = form.login.trim()
    if (form.provider != "key") require(name.isNotEmpty() && form.password.isNotEmpty())
    when (form.provider) {
        ANILIBERTY -> AppDataStore.saveAniLibertyToken(AniLibertyAccount.login(name, form.password))
        ANIMEGO -> AppDataStore.saveAnimeGoSession(AnimeGoAccount.login(name, form.password))
        YUMMY -> {
            val key = form.key.trim().ifBlank { AppDataStore.yummyAppKey.first() }
            require(key.isNotBlank())
            val session = YummyAccount.login(key, name, form.password)
            AppDataStore.connectYummy(key, session)
        }
        "key" -> {
            val key = form.key.trim()
            require(key.isNotBlank())
            createYummyClient(key).genreIds()
            AppDataStore.saveYummyAppKey(key)
            return "Ключ YummyAnime сохранён"
        }
        else -> throw IllegalArgumentException()
    }
    return "${form.provider} · Вход выполнен"
}

@Serializable
internal class LoginPacket(val sender: String, val nonce: String, val payload: String)

internal class PairingSession(val provider: String = "") {
    private val keys = TweetNaclFast.Box.keyPair()
    val publicKey: String = Base64.getEncoder().encodeToString(keys.publicKey)
    val pin = SecureRandom().nextInt(1_000_000).toString().padStart(6, '0')
    private var attempts = 0
    private val used = mutableSetOf<String>()
    val expired get() = attempts >= 5

    fun open(packet: LoginPacket): LoginForm? {
        check(!expired)
        val decoder = Base64.getDecoder()
        val sender = decoder.decode(packet.sender)
        val nonce = decoder.decode(packet.nonce)
        require(sender.size == 32 && nonce.size == 24)
        val box = TweetNaclFast.Box(sender, keys.secretKey)
        val bytes = requireNotNull(box.open(decoder.decode(packet.payload), nonce))
        val form = apiJson.decodeFromString<LoginForm>(bytes.decodeToString())
        require(used.add(packet.nonce))
        attempts++
        if (form.pin != pin) return null
        require(provider.isEmpty() || provider == form.provider || provider == YUMMY && form.provider == "key")
        return form
    }
}

internal fun Context.pairingAddress(): String {
    val cm = getSystemService(ConnectivityManager::class.java)
    val addresses = cm.getLinkProperties(cm.activeNetwork)?.linkAddresses.orEmpty().map { it.address }
    val address = addresses.firstOrNull { it is Inet4Address && it.isSiteLocalAddress }
        ?: NetworkInterface.getNetworkInterfaces().toList().filter { it.isUp && !it.isLoopback }
            .flatMap { it.inetAddresses.toList() }.first { it is Inet4Address && it.isSiteLocalAddress }
    return requireNotNull(address.hostAddress)
}

internal class LocalAuthServer(
    address: String, private val pairing: PairingSession, private val hasKey: Boolean,
    private val asset: (String) -> String, port: Int = 52638, private val login: suspend (LoginForm) -> String = ::signIn
) : Closeable {
    private val socket = try { ServerSocket(port, 6) } catch (_: BindException) { ServerSocket(0, 6) }
    val url = "http://$address:${socket.localPort}/"
    private val connections = Collections.synchronizedSet(mutableSetOf<Socket>())
    private val workers = Semaphore(4)
    private val submitting = Mutex()
    val result = CompletableDeferred<String>()

    suspend fun serve() = coroutineScope {
        while (isActive && !socket.isClosed) {
            val client = try { socket.accept() } catch (e: SocketException) {
                if (socket.isClosed) break else throw e
            }
            if (!workers.tryAcquire()) { client.close(); continue }
            connections.add(client)
            launch(Dispatchers.IO) {
                try {
                    client.use { handle(it) }
                } catch (e: CancellationException) { throw e }
                catch (_: Exception) { /* closed or malformed client */ }
                finally { connections.remove(client); workers.release() }
            }
        }
    }

    override fun close() {
        socket.close()
        synchronized(connections) { connections.forEach { runCatching { it.close() } } }
    }

    private suspend fun handle(client: Socket) {
        client.soTimeout = 5000
        fun reply(code: Int, body: String, type: String = "text/plain") {
            val data = body.toByteArray()
            val headers = listOf("HTTP/1.1 $code Response", "Content-Type: $type; charset=utf-8",
                "Content-Length: ${data.size}", "Cache-Control: no-store", "Connection: close",
                "Referrer-Policy: no-referrer", "X-Content-Type-Options: nosniff", "X-Frame-Options: DENY",
                "Content-Security-Policy: default-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
            client.getOutputStream().apply {
                write((headers.joinToString("\r\n") + "\r\n\r\n").toByteArray())
                write(data)
                flush()
            }
        }
        val input = BufferedInputStream(client.getInputStream())
        val header = StringBuilder()
        while (!header.endsWith("\r\n\r\n")) {
            if (header.length >= 8192) return reply(431, "")
            val byte = input.read()
            if (byte < 0) return
            header.append(byte.toChar())
        }
        val lines = header.toString().split("\r\n")
        val request = lines.first().split(" ")
        fun field(name: String) = lines.drop(1).filter { it.substringBefore(':').equals(name, true) }
            .singleOrNull()?.substringAfter(':')?.trim()
        val host = field("Host")
        if (host !in listOf(url.removePrefix("http://").removeSuffix("/"), "127.0.0.1:${socket.localPort}",
                "localhost:${socket.localPort}")) return reply(403, "")
        val path = request.getOrNull(1)
        if (request.first() == "GET") return when (path) {
            "/" -> reply(200, asset("index.html").replace("@PUBLIC@", pairing.publicKey)
                .replace("@PROVIDER@", pairing.provider).replace("@KEY@", hasKey.toString()), "text/html")
            "/auth.js", "/nacl.js" -> reply(200, asset(path.drop(1)), "application/javascript")
            "/auth.css" -> reply(200, asset("auth.css"), "text/css")
            else -> reply(404, "")
        }
        if (request.first() != "POST" || path != "/login") return reply(404, "")
        if (field("Origin") != "http://$host" || field("Content-Type") != "application/json" ||
            field("Transfer-Encoding") != null) return reply(403, "")
        val length = field("Content-Length")?.toIntOrNull() ?: return reply(400, "")
        if (length !in 1..16384) return reply(413, "")
        val data = ByteArray(length)
        java.io.DataInputStream(input).readFully(data)
        if (!submitting.tryLock()) return reply(409, "Вход уже выполняется")
        try {
            if (result.isCompleted || pairing.expired) return reply(410, "Запросите новый код на ТВ")
            val form = try { pairing.open(apiJson.decodeFromString<LoginPacket>(data.decodeToString())) }
                catch (_: Exception) { return reply(400, "Обновите страницу и повторите попытку") }
            if (form == null) return reply(403, "Проверьте код на телевизоре")
            val message = try {
                currentCoroutineContext().ensureActive()
                login(form)
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { return reply(422, "Не удалось войти. Проверьте данные и соединение с сервисом.") }
            try { reply(200, message) } finally { result.complete(message) }
        } finally {
            if (pairing.expired) result.complete("Лимит попыток исчерпан. Получите новый код.")
            submitting.unlock()
        }
    }
}
