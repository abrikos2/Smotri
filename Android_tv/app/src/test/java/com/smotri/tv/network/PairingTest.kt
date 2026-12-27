package com.smotri.tv.network

import com.iwebpp.crypto.TweetNaclFast
import kotlinx.coroutines.*
import kotlinx.serialization.encodeToString
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.junit.Assert.*
import org.junit.Test
import java.net.Socket
import java.security.SecureRandom
import java.util.Base64

class PairingTest {
    private fun packet(session: PairingSession, pin: String, provider: String = "AnimeGo"): LoginPacket {
        val client = TweetNaclFast.Box.keyPair()
        val nonce = ByteArray(24).also { SecureRandom().nextBytes(it) }
        val bytes = apiJson.encodeToString(LoginForm(pin, provider, "test@example.test", "Пробел + &=/")).toByteArray()
        val encrypted = TweetNaclFast.Box(Base64.getDecoder().decode(session.publicKey), client.secretKey).box(bytes, nonce)
        val enc = Base64.getEncoder()
        return LoginPacket(enc.encodeToString(client.publicKey), enc.encodeToString(nonce), enc.encodeToString(encrypted))
    }

    @Test fun pairingIsLimitedToOneSessionAndTheSelectedProvider() {
        val session = PairingSession("AnimeGo")
        val message = packet(session, session.pin)
        assertEquals("Пробел + &=/", session.open(message)?.password)
        assertTrue(runCatching { session.open(message) }.isFailure)
        assertTrue(runCatching { PairingSession().open(message) }.isFailure)
        assertTrue(runCatching { session.open(packet(session, session.pin, "YummyAnime")) }.isFailure)
    }

    @Test fun attemptsAreBounded() {
        val session = PairingSession()
        repeat(5) { assertNull(session.open(packet(session, "invalid"))) }
        assertTrue(session.expired)
    }

    @Test fun loopbackLoginHandlesFragmentedPacketsAndNeverExposesTokens() = runBlocking {
        val session = PairingSession()
        var received = 0
        val server = LocalAuthServer("127.0.0.1", session, false, { "test" }, port = 0) {
            assertEquals("Пробел + &=/", it.password)
            received++
            "OK"
        }
        val job = launch(Dispatchers.IO) { server.serve() }
        try {
            val client = OkHttpClient()
            val old = Request.Builder().url(server.url + "status").build()
            client.newCall(old).execute().use { assertEquals(404, it.code) }
            val invalid = old.newBuilder().url(server.url + "login").header("Origin", "https://example.test")
                .post("{}".toRequestBody("application/json".toMediaType())).build()
            client.newCall(invalid).execute().use { assertEquals(403, it.code) }
            val data = apiJson.encodeToString(packet(session, session.pin))
            val host = server.url.removePrefix("http://").removeSuffix("/")
            Socket("127.0.0.1", host.substringAfter(':').toInt()).use { socket ->
                socket.soTimeout = 4000
                val output = socket.getOutputStream()
                output.write("POST /login HTTP/1.1\r\nHo".toByteArray())
                output.flush()
                delay(30)
                output.write(("st: $host\r\nOrigin: http://$host\r\nContent-Type: application/json\r\n" +
                    "Content-Length: ${data.length}\r\n\r\n$data").toByteArray())
                output.flush()
                val response = socket.getInputStream().bufferedReader().readText()
                assertTrue(response.startsWith("HTTP/1.1 200"))
                assertTrue(response.endsWith("OK"))
                assertFalse(response.contains("test@example"))
            }
            assertEquals("OK", withTimeout(2000) { server.result.await() })
            assertEquals(1, received)
        } finally { server.close(); job.cancelAndJoin() }
    }
}
