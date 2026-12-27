package com.smotri.tv.model

import androidx.room.Entity
import androidx.room.Embedded

@Entity(tableName = "title_visits", primaryKeys = ["source", "id"])
data class TitleVisit(
    @Embedded val card: TitleCardItem,
    val openedAt: Long = System.currentTimeMillis(),
    val hidden: Boolean = false
)

@Entity(tableName = "history", primaryKeys = ["source", "releaseId", "episodeId"])
data class WatchProgress(
    val releaseId: Int,
    val title: String,
    val poster: String?,
    val episodeId: String,
    val episodeNumber: Double,
    val position: Double,
    val duration: Double,
    val voice: String?,
    val completedEpisodeIds: String = "[]",
    val updatedAt: Long = System.currentTimeMillis(),
    val source: String,
    val sourceId: String?,
    val titleYear: Int?,
    val shikimoriId: Int?,
    @androidx.room.ColumnInfo(defaultValue = "0") val hidden: Boolean = false,
    val genreNames: String? = null
)
