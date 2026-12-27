package com.smotri.tv

import android.graphics.ImageFormat
import android.media.ImageReader
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.room.Room
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.smotri.tv.db.Favorite
import com.smotri.tv.db.LibraryDatabase
import com.smotri.tv.model.*
import com.smotri.tv.playback.createNativePlayer
import com.smotri.tv.playback.nativeMediaItem
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files

/** Offline HLS through the same Media3 factory as the TV. No account or real library is used. */
@RunWith(AndroidJUnit4::class)
class NativePlaybackDeviceTest {
    private val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext

    @Test fun decodedFramesCanResumeAfterRecreatingThePlayerAndDatabase() = runBlocking {
        val temp = Files.createTempDirectory(context.cacheDir.toPath(), "native-playback").toFile()
        val name = "test-${temp.name}.db"
        fun database() = Room.databaseBuilder(context, LibraryDatabase::class.java, name).build()
        try {
            // Generated 8 s, 320×180 H.264 gradient with no audio. Deliberately omit the playlist extension.
            instrumentation.context.assets.open("silent.ts").use { input ->
                File(temp, "segment.ts").outputStream().use { input.copyTo(it) }
            }
            val playlist = File(temp, "stream")
            playlist.writeText("""#EXTM3U
                |#EXT-X-VERSION:3
                |#EXT-X-TARGETDURATION:8
                |#EXT-X-MEDIA-SEQUENCE:0
                |#EXTINF:8.0,
                |segment.ts
                |#EXT-X-ENDLIST
                |""".trimMargin())
            val url = Uri.fromFile(playlist).toString()
            val (position, duration) = decode(url, 0)
            assertTrue(position in 700L..4_000L)
            assertEquals(8_000L, duration)
            val watch = WatchProgress(42, "Тест", null, "42:1", 1.0, position/1000.0, duration/1000.0,
                null, source = "AniLiberty", sourceId = "42", titleYear = 2026, shikimoriId = null)
            val db = database()
            try {
                db.library().visit(TitleVisit(watch.card()))
                assertTrue(db.library().history().first().isEmpty())
                db.library().saveAndShow(watch)
                db.library().add(Favorite(watch.card()))
            } finally { db.close() }
            val next = database()
            try {
                val library = next.library()
                val saved = library.history().first().single()
                assertEquals(position.toDouble(), saved.resumeMs.toDouble(), 1.0)
                assertEquals(1, library.visits().first().recentCards(listOf(saved)).size)
                assertEquals(1, listOf(saved).continueWatchingCards().size)
                assertEquals(watch.card(), library.favorites().first().single().card)
                val (resumed, _) = decode(url, saved.resumeMs)
                assertTrue(resumed >= saved.resumeMs + 700)
                library.updateHistory(listOf(saved), true, library.visits().first())
                assertTrue(library.visits().first().recentCards(library.history().first()).isEmpty())
                library.updateHistory(listOf(saved), false, library.visits().first())
                assertEquals(saved.resumeMs, library.history().first().single().resumeMs)
                library.updateBookmark(listOf(watch.card()), null)
                assertTrue(library.favorites().first().isEmpty())
            } finally { next.close() }
        } finally {
            context.deleteDatabase(name)
            temp.deleteRecursively()
        }
        Unit
    }

    private suspend fun decode(url: String, start: Long) = withContext(Dispatchers.Main) {
        val surface = ImageReader.newInstance(320, 180, ImageFormat.PRIVATE, 3)
        val frame = CompletableDeferred<Unit>()
        surface.setOnImageAvailableListener({ reader ->
            reader.acquireLatestImage()?.use { frame.complete(Unit) }
        }, Handler(Looper.getMainLooper()))
        val player = createNativePlayer(context, 1.25f)
        try {
            player.addListener(object : Player.Listener {
                override fun onPlayerError(error: PlaybackException) { frame.completeExceptionally(error) }
            })
            player.setVideoSurface(surface.surface)
            player.setMediaItem(nativeMediaItem(url, isHls = true), start)
            player.prepare()
            player.play()
            withTimeout(15_000) {
                frame.await()
                while (player.currentPosition < start + 700) {
                    player.playerError?.let { throw it }
                    delay(30)
                }
            }
            player.pause()
            assertEquals(1.25f, player.playbackParameters.speed, 0.001f)
            assertEquals(320, player.videoSize.width)
            player.currentPosition to player.duration
        } finally {
            player.release()
            surface.setOnImageAvailableListener(null, null)
            surface.close()
        }
    }
}
