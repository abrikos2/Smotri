package com.smotri.tv.db

import com.smotri.tv.model.PlaybackOption
import com.smotri.tv.model.PlaybackPriorities
import com.smotri.tv.model.VoicePreference
import com.smotri.tv.model.WatchProgress
import kotlinx.coroutines.flow.Flow

/** Only the local state needed by one playback session. */
interface PlaybackStore {
    val watchHistory: Flow<List<WatchProgress>>
    val priorities: Flow<PlaybackPriorities>
    suspend fun loadVoice(key: String, legacyKey: String): VoicePreference?
    fun rememberStudios(options: List<PlaybackOption>)
    fun rememberVoice(key: String, pref: VoicePreference)
    fun saveWatchProgress(progress: WatchProgress)
}
