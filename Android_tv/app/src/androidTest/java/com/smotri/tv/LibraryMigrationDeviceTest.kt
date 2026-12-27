package com.smotri.tv

import android.content.Context
import androidx.room.Room
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.smotri.tv.db.LibraryDatabase
import com.smotri.tv.db.migrateLibrary2To3
import com.smotri.tv.db.migrateLibrary3To4
import com.smotri.tv.model.*
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LibraryMigrationDeviceTest {
    @Test fun v2RetainsProgressFavoritesCacheAndVisibility() = runBlocking {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val name = "test-upgrade-${System.nanoTime()}.db"
        try {
            ctx.openOrCreateDatabase(name, Context.MODE_PRIVATE, null).use { db ->
                db.execSQL("""CREATE TABLE history (
                    releaseId INTEGER NOT NULL, title TEXT NOT NULL, poster TEXT, episodeId TEXT NOT NULL,
                    episodeNumber REAL NOT NULL, position REAL NOT NULL, duration REAL NOT NULL, voice TEXT,
                    completedEpisodeIds TEXT NOT NULL, updatedAt INTEGER NOT NULL, source TEXT NOT NULL,
                    sourceId TEXT, titleYear INTEGER, shikimoriId INTEGER, hidden INTEGER NOT NULL DEFAULT 0,
                    genreNames TEXT, PRIMARY KEY(source, releaseId, episodeId))""")
                db.execSQL("""CREATE TABLE favorites (
                    savedAt INTEGER NOT NULL, category TEXT NOT NULL DEFAULT 'FAVORITES',
                    id TEXT NOT NULL, title TEXT NOT NULL, year INTEGER, posterUrl TEXT, source TEXT NOT NULL,
                    subtitle TEXT NOT NULL, updated TEXT, progress REAL NOT NULL, shikimoriId INTEGER,
                    PRIMARY KEY(source, id))""")
                db.execSQL("CREATE TABLE feed_cache (name TEXT NOT NULL, cards TEXT NOT NULL, PRIMARY KEY(name))")
                db.execSQL("""INSERT INTO history VALUES
                    (1, 'Тест', NULL, '1:2', 2, 27.106, 65, NULL, '[]', 100, 'AniLiberty', '1', 2026, 14, 0, NULL),
                    (2, 'Скрытый', NULL, '2:1', 1, 15, 65, NULL, '[]', 90, 'YummyAnime', '2', 2025, 15, 1, NULL)""")
                db.execSQL("""INSERT INTO favorites VALUES
                    (1, 'PLANNED', '1', 'Тест', 2026, NULL, 'AniLiberty', '', NULL, 0, 14)""")
                db.execSQL("INSERT INTO feed_cache VALUES ('test', '[]')")
                db.version = 2
            }
            val upgraded = Room.databaseBuilder(ctx, LibraryDatabase::class.java, name)
                .addMigrations(migrateLibrary2To3, migrateLibrary3To4).build()
            try {
                val dao = upgraded.library()
                val history = dao.history().first()
                assertEquals(2, history.size)
                assertEquals(27_106L, history.first().resumeMs)
                assertTrue(history.last().hidden)
                assertEquals(BookmarkCategory.PLANNED, dao.favorites().first().single().category)
                assertEquals("[]", dao.cached("test")?.cards)
                assertEquals("Тест", dao.visits().first().recentCards(history).single().title)
                dao.recordVisit(emptyList(), TitleVisit(history.first().card()))
                assertEquals(1, dao.visits().first().recentCards(history).size)
                assertEquals(history, dao.history().first())
            } finally { upgraded.close() }
        } finally { ctx.deleteDatabase(name) }
        Unit
    }
}
