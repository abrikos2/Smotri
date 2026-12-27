package com.smotri.tv.playback

import android.content.Context
import androidx.annotation.OptIn
import androidx.media3.common.MediaItem
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy

@OptIn(UnstableApi::class)
internal fun createNativePlayer(context: Context, speed: Float): ExoPlayer {
    val sources = DefaultMediaSourceFactory(context)
        .setLoadErrorHandlingPolicy(DefaultLoadErrorHandlingPolicy(1))
    return ExoPlayer.Builder(context).setMediaSourceFactory(sources).build().apply {
        setPlaybackSpeed(speed)
    }
}

internal fun nativeMediaItem(url: String, isHls: Boolean): MediaItem =
    MediaItem.Builder().setUri(url).apply {
        // Published HLS links can point to an endpoint without an .m3u8 suffix.
        if (isHls) setMimeType(MimeTypes.APPLICATION_M3U8)
    }.build()

// Do not play the default (often Japanese) track while Media3 discovers the renditions.
internal fun ExoPlayer.selectDub(label: String?, unavailable: () -> Unit) {
    if (label == null) return
    trackSelectionParameters = trackSelectionParameters.buildUpon()
        .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, true).build()
    addListener(object : Player.Listener {
        override fun onTracksChanged(tracks: Tracks) {
            if (tracks.groups.isEmpty()) return
            val audio = tracks.groups.filter { it.type == C.TRACK_TYPE_AUDIO }
            for (group in audio) {
                for (index in 0 until group.length) {
                    if (!group.isTrackSupported(index) || group.getTrackFormat(index).label != label) continue
                    if (group.isTrackSelected(index)) return
                    trackSelectionParameters = trackSelectionParameters.buildUpon()
                        .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, index))
                        .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, false).build()
                    return
                }
            }
            removeListener(this)
            unavailable()
        }
    })
}
