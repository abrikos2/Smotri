package com.smotri.tv

import android.content.ContentProvider
import android.content.ContentValues
import android.database.MatrixCursor
import android.net.Uri
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.model.WatchProgress
import com.smotri.tv.model.libraryKey
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

internal fun List<WatchProgress>.recentTitles() =
    filter { !it.hidden && it.position > 0 && it.duration > 0 }
        .sortedByDescending { it.updatedAt }.distinctBy { it.libraryKey }

class HistoryProvider : ContentProvider() {
    override fun onCreate(): Boolean {
        AppDataStore.initDataStore(requireNotNull(context))
        return true
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
                       selectionArgs: Array<out String>?, sortOrder: String?): MatrixCursor {
        if (callingPackage != "com.techgenius.tvoslauncher") throw SecurityException()
        require(uri.path == "/recent")
        val cursor = MatrixCursor(arrayOf("title", "poster", "episode", "position", "duration", "key"))
        val items = runBlocking { withTimeout(2500) { AppDataStore.watchHistory.first() } }
        for (item in items.recentTitles().take(16)) {
            cursor.addRow(arrayOf<Any?>(item.title, item.poster, item.episodeNumber.toString().removeSuffix(".0"),
                (item.position * 1000).toLong(), (item.duration * 1000).toLong(), item.libraryKey))
        }
        return cursor
    }

    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException()
}
