package com.smotri.tv.db

import androidx.room.*
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import com.smotri.tv.model.BookmarkCategory
import com.smotri.tv.model.titleNumber
import com.smotri.tv.model.TitleCardItem
import com.smotri.tv.model.WatchProgress
import com.smotri.tv.model.TitleVisit
import kotlinx.coroutines.flow.Flow

@Entity(tableName = "favorites", primaryKeys = ["source", "id"])
data class Favorite(
    @Embedded val card: TitleCardItem,
    val savedAt: Long = System.currentTimeMillis(),
    @ColumnInfo(defaultValue = "'FAVORITES'") val category: BookmarkCategory = BookmarkCategory.FAVORITES,
    val libertyId: Int? = null, val yummyId: Int? = null
)

// Only the presentation data is cached. Episode URLs are resolved again on playback.
@Entity(tableName = "feed_cache")
data class CachedRow(@PrimaryKey val name: String, val cards: String)

@Dao
interface LibraryDao {
    @Query("SELECT * FROM title_visits ORDER BY openedAt DESC")
    fun visits(): Flow<List<TitleVisit>>

    @Upsert
    suspend fun visit(entry: TitleVisit)

    @Delete
    suspend fun removeVisits(items: List<TitleVisit>)

    @Transaction
    suspend fun recordVisit(previous: List<TitleVisit>, entry: TitleVisit) {
        removeVisits(previous)
        visit(entry)
    }

    @Query("UPDATE title_visits SET openedAt=:at, hidden=0 WHERE source=:source AND id=:id")
    suspend fun touchVisit(source: String, id: String, at: Long)

    @Query("SELECT * FROM history ORDER BY updatedAt DESC")
    fun history(): Flow<List<WatchProgress>>

    @Upsert
    suspend fun savePage(records: List<WatchProgress>)

    @Upsert
    suspend fun save(progress: WatchProgress)

    @Query("DELETE FROM history WHERE source = :source AND releaseId = :id")
    suspend fun forget(source: String, id: Int)

    @Query("UPDATE history SET hidden = :hidden WHERE source = :source AND releaseId = :id AND hidden != :hidden")
    suspend fun visibility(source: String, id: Int, hidden: Boolean)

    @Transaction
    suspend fun updateHistory(records: List<WatchProgress>, hidden: Boolean?, titles: List<TitleVisit> = emptyList()) {
        if (hidden != null) titles.forEach { visit(it.copy(hidden = hidden)) }
        records.distinctBy { it.source to it.releaseId }.forEach {
            if (hidden == null) forget(it.source, it.releaseId) else visibility(it.source, it.releaseId, hidden)
        }
    }

    @Transaction
    suspend fun saveAndShow(progress: WatchProgress) {
        save(progress)
        progress.sourceId?.let { touchVisit(progress.source, it, progress.updatedAt) }
        visibility(progress.source, progress.releaseId, false)
    }

    @Query("SELECT * FROM favorites ORDER BY savedAt DESC")
    fun favorites(): Flow<List<Favorite>>

    @Upsert
    suspend fun add(favorite: Favorite)

    @Query("DELETE FROM favorites WHERE source = :source AND id = :id")
    suspend fun remove(source: String, id: String)

    @Transaction
    suspend fun updateBookmark(duplicates: List<TitleCardItem>, value: Favorite?) {
        duplicates.forEach { remove(it.source, it.id) }
        if (value != null) add(value)
    }

    @Query("SELECT * FROM feed_cache WHERE name = :name")
    suspend fun cached(name: String): CachedRow?

    @Upsert
    suspend fun cache(row: CachedRow)

    @Query("DELETE FROM feed_cache")
    suspend fun clearCache()
}

@Database(
    entities = [WatchProgress::class, Favorite::class, CachedRow::class, TitleVisit::class],
    version = 4, exportSchema = false
)
abstract class LibraryDatabase : RoomDatabase() {
    abstract fun library(): LibraryDao
}

// v1 assigned zero to every external title. Its sourceId still contains the original path or numeric ID.
internal val migrateLibrary1To2 = object : Migration(1, 2) {
    override fun migrate(db: SupportSQLiteDatabase) {
        db.execSQL("ALTER TABLE favorites ADD COLUMN shikimoriId INTEGER")
        db.execSQL("ALTER TABLE favorites ADD COLUMN category TEXT NOT NULL DEFAULT 'FAVORITES'")
        db.execSQL("ALTER TABLE history ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0")
        db.execSQL("ALTER TABLE history ADD COLUMN genreNames TEXT")
        val fixes = mutableListOf<Pair<Long, Int>>()
        db.query("SELECT rowid, source, sourceId FROM history WHERE releaseId=0 AND sourceId IS NOT NULL").use { rows ->
            while (rows.moveToNext()) {
                val id = runCatching { titleNumber(rows.getString(1), rows.getString(2)) }.getOrNull() ?: continue
                fixes.add(rows.getLong(0) to id)
            }
        }
        fixes.forEach { (row, id) ->
            // In case a newer record already uses this ID, keep the newest position.
            db.execSQL("""DELETE FROM history WHERE rowid=? AND EXISTS(
                SELECT 1 FROM history newer WHERE newer.source=history.source AND newer.releaseId=?
                AND newer.episodeId=history.episodeId AND newer.updatedAt>=history.updatedAt)""", arrayOf<Any>(row, id))
            db.execSQL("UPDATE OR REPLACE history SET releaseId=? WHERE rowid=?", arrayOf<Any>(id, row))
        }
    }
}

// Browsing a title must never create a playback position or a synthetic episode.
internal val migrateLibrary2To3 = object : Migration(2, 3) {
    override fun migrate(db: SupportSQLiteDatabase) {
        db.execSQL("""CREATE TABLE IF NOT EXISTS title_visits (
            openedAt INTEGER NOT NULL, hidden INTEGER NOT NULL,
            id TEXT NOT NULL, title TEXT NOT NULL, year INTEGER, posterUrl TEXT, source TEXT NOT NULL,
            subtitle TEXT NOT NULL, updated TEXT, progress REAL NOT NULL, shikimoriId INTEGER,
            PRIMARY KEY(source, id))""")
    }
}

internal val migrateLibrary3To4 = object : Migration(3, 4) {
    override fun migrate(db: SupportSQLiteDatabase) {
        db.execSQL("ALTER TABLE favorites ADD COLUMN libertyId INTEGER")
        db.execSQL("ALTER TABLE favorites ADD COLUMN yummyId INTEGER")
    }
}
