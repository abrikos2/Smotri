package com.smotri.tv.ui

import android.os.SystemClock
import android.view.ViewGroup
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.common.*
import com.smotri.tv.playback.createNativePlayer
import com.smotri.tv.playback.nativeMediaItem
import com.smotri.tv.playback.selectDub
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.db.PlaybackSettings
import com.smotri.tv.model.episodeLabel
import com.smotri.tv.playback.ActiveSegment
import com.smotri.tv.playback.SkipCountdown
import com.smotri.tv.playback.activeSegment
import com.smotri.tv.ui.theme.SmotriTheme
import com.smotri.tv.viewmodel.PlayerState
import com.smotri.tv.viewmodel.PlayerViewModel
import com.smotri.tv.viewmodel.sameStream
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive

@Composable
fun PlayerScreen(viewModel: PlayerViewModel, onBack: () -> Unit) {
    val media by viewModel.state.collectAsState()
    val settings by AppDataStore.playbackSettings.collectAsState(initial = null)
    val watchedSegments = remember(media.episodeNumber) { mutableStateListOf<ActiveSegment>() }
    Box(Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
        when {
            media.error != null -> PlaybackError(media, viewModel, onBack)
            media.mediaUrl == null || settings == null -> {
                BackHandler(onBack = onBack)
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    CircularProgressIndicator(color = SmotriTheme.accent)
                    Spacer(Modifier.height(20.dp))
                    Text("Серия ${media.episodeNumber.episodeLabel()}", fontSize = 18.sp, color = Color.White)
                }
            }
            else -> key(media.episodeNumber, media.mediaUrl, media.option?.id) {
                PlaybackSurface(media, viewModel, watchedSegments, requireNotNull(settings), onBack)
            }
        }
    }
}

@Composable
private fun PlaybackError(media: PlayerState, viewModel: PlayerViewModel, onBack: () -> Unit) {
    var panel by remember { mutableStateOf(PlayerPanel.NONE) }
    var cursor by remember { mutableIntStateOf(0) }
    val actions = buildList {
        add("ПОВТОРИТЬ" to PlayerPanel.NONE)
        if (media.options.isNotEmpty()) add("ОЗВУЧКА" to PlayerPanel.VOICE)
        if (media.episodeNumbers.size > 1) add("СЕРИИ" to PlayerPanel.EPISODES)
    }
    BackHandler(panel == PlayerPanel.NONE, onBack)
    Column(Modifier.fillMaxWidth().padding(48.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Text("Серия ${media.episodeNumber.episodeLabel()}", color = SmotriTheme.muted, fontSize = 16.sp)
        Spacer(Modifier.height(12.dp))
        Text(media.error.orEmpty(), fontSize = 21.sp, color = Color.White, textAlign = TextAlign.Center)
        Spacer(Modifier.height(32.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
            actions.forEachIndexed { index, (text, destination) ->
                ActionButton(text, index == cursor && panel == PlayerPanel.NONE, {
                    when (it) {
                        Key.DirectionLeft -> cursor = (cursor - 1).coerceAtLeast(0)
                        Key.DirectionRight -> cursor = (cursor + 1).coerceAtMost(actions.lastIndex)
                        else -> return@ActionButton false
                    }
                    true
                }) {
                    if (destination == PlayerPanel.NONE) viewModel.retry() else panel = destination
                }
            }
        }
    }
    PlayerMenus(media, panel, { panel = it }, 1f, null, emptyList(),
        { viewModel.select(it, media.startMs, media.autoplay) }, {}, { viewModel.load(it) })
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
@Composable
private fun PlaybackSurface(
    media: PlayerState, viewModel: PlayerViewModel, watchedSegments: MutableList<ActiveSegment>,
    settings: PlaybackSettings, onBack: () -> Unit
) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val player = remember { createNativePlayer(context, settings.speed) }
    val previous = media.episodeNumbers.lastOrNull { it < media.episodeNumber }
    val next = media.episodeNumbers.firstOrNull { it > media.episodeNumber }
    var playing by remember { mutableStateOf(false) }
    var ready by remember { mutableStateOf(false) }
    var buffering by remember { mutableStateOf(true) }
    var ended by remember { mutableStateOf(false) }
    var position by remember(media.episodeNumber) { mutableLongStateOf(media.startMs) }
    var duration by remember { mutableLongStateOf(0L) }
    var buffered by remember { mutableLongStateOf(0L) }
    var heights by remember { mutableStateOf(emptyList<Int>()) }
    var height by remember { mutableStateOf(media.qualityHeight) }
    var actualHeight by remember { mutableStateOf<Int?>(null) }
    var seekPreview by remember { mutableStateOf<Long?>(null) }
    var resumeAfterSeek by remember { mutableStateOf(false) }
    var panel by remember { mutableStateOf(if (media.finishedBefore) PlayerPanel.END else PlayerPanel.NONE) }
    var completionHandled by remember { mutableStateOf(false) }
    var row by remember { mutableStateOf(PlayerRow.TRACK) }
    var transport by remember { mutableIntStateOf(0) }
    var tool by remember { mutableIntStateOf(0) }
    var visible by remember { mutableStateOf(true) }
    var interaction by remember { mutableIntStateOf(0) }
    var exiting by remember { mutableStateOf(false) }
    val segment = media.markers.activeSegment(position, duration)
    val prompt = segment?.takeIf { it !in watchedSegments && seekPreview == null && panel == PlayerPanel.NONE }
    var skipChoice by remember(segment) { mutableStateOf(SegmentChoice.SKIP) }
    var countdown by remember { mutableIntStateOf(5) }

    fun reveal() {
        if (!visible) {
            transport = 0
            row = PlayerRow.TRACK
        }
        visible = true
        interaction++
    }
    fun save() {
        if (ready) viewModel.saveProgress(media, player.currentPosition, player.duration)
    }
    fun goTo(episode: Double?) {
        if (episode == null || !viewModel.state.value.sameStream(media)) return
        save()
        viewModel.load(episode)
    }
    fun seek(to: Long) {
        position = to.coerceIn(0L, duration.takeIf { it > 0 } ?: Long.MAX_VALUE)
        player.seekTo(position)
    }
    fun replay() {
        watchedSegments.clear()
        completionHandled = false
        ended = false
        seek(0L)
        player.play()
    }
    fun toggle() {
        if (ended) {
            replay()
        } else if (player.playWhenReady) {
            player.pause()
            save()
        } else player.play()
    }

    DisposableEffect(player, lifecycle) {
        val events = object : Player.Listener {
            override fun onVideoSizeChanged(videoSize: VideoSize) {
                actualHeight = videoSize.height.takeIf { it > 0 }
            }
            override fun onIsPlayingChanged(isPlaying: Boolean) { playing = isPlaying }
            override fun onPlaybackStateChanged(playbackState: Int) {
                ended = playbackState == Player.STATE_ENDED
                if (!ended) completionHandled = false
                buffering = playbackState == Player.STATE_BUFFERING
                if (ended) reveal()
                if (playbackState == Player.STATE_READY && !ready) {
                    ready = true
                    viewModel.onReady(media)
                }
            }
            override fun onTracksChanged(tracks: Tracks) {
                heights = if (media.streamsByQuality.isNotEmpty()) media.streamsByQuality.keys.sortedDescending()
                else tracks.groups.filter { it.type == C.TRACK_TYPE_VIDEO }
                    .flatMap { group -> (0 until group.length).mapNotNull { i ->
                        group.getTrackFormat(i).height.takeIf { it > 0 && group.isTrackSupported(i) }
                    } }.distinct().sortedDescending()
                if (media.option?.quality == null && heights.isNotEmpty() && height !in heights) height = null
            }
            override fun onPlayerError(error: PlaybackException) {
                viewModel.recover(media, player.currentPosition, player.playWhenReady)
            }
        }
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE) {
                player.pause()
                resumeAfterSeek = false
                seekPreview = null
                save()
                reveal()
            }
        }
        lifecycle.addObserver(observer)
        player.addListener(events)
        try {
            player.selectDub(media.audioLabel) { viewModel.recover(media, player.currentPosition, player.playWhenReady) }
            player.setMediaItem(nativeMediaItem(requireNotNull(media.mediaUrl), media.isHls), position)
            player.prepare()
            player.playWhenReady = media.autoplay && !media.finishedBefore &&
                lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
        } catch (_: Exception) {
            viewModel.recover(media, position, media.autoplay)
        }
        onDispose {
            lifecycle.removeObserver(observer)
            player.removeListener(events)
            save()
            player.release()
        }
    }

    LaunchedEffect(settings.speed) { player.setPlaybackSpeed(settings.speed) }
    LaunchedEffect(height) {
        if (media.option?.quality == null && media.streamsByQuality.isEmpty()) {
            player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                .setMaxVideoSize(Int.MAX_VALUE, height ?: Int.MAX_VALUE).build()
        }
    }
    LaunchedEffect(interaction, playing, panel, visible) {
        if (playing && panel == PlayerPanel.NONE && visible) {
            delay(4_000)
            visible = false
        }
    }

    LaunchedEffect(player, settings.autoNext, settings.autoSkip) {
        var savedAt = SystemClock.elapsedRealtime()
        val timer = SkipCountdown()
        while (isActive) {
            position = player.currentPosition.coerceAtLeast(0)
            duration = player.duration.coerceAtLeast(0)
            buffered = player.bufferedPosition.coerceAtLeast(0)
            if (ended && !completionHandled && panel == PlayerPanel.NONE &&
                lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) {
                completionHandled = true
                if (settings.autoNext && next != null) {
                    goTo(next)
                    break
                }
                save()
                panel = PlayerPanel.END
            }
            val active = media.markers.activeSegment(position, duration)?.takeIf {
                settings.autoSkip && it !in watchedSegments
            }
            if (timer.update(active, position, playing)) active?.let { seek(it.endMs) }
            countdown = timer.remainingSeconds
            val now = SystemClock.elapsedRealtime()
            if (playing && now - savedAt >= 5_000) {
                save()
                savedAt = now
            }
            delay(250)
        }
    }
    LaunchedEffect(prompt) {
        if (prompt != null) visible = false
    }

    fun finishSeeking(apply: Boolean) {
        val target = seekPreview ?: return
        seekPreview = null
        if (apply) {
            seek(target)
            save()
        }
        if (resumeAfterSeek) player.play()
        resumeAfterSeek = false
        reveal()
    }
    fun preview(direction: Int) {
        if (duration <= 0L || !player.isCurrentMediaItemSeekable) return
        if (seekPreview == null) {
            resumeAfterSeek = player.playWhenReady
            player.pause()
        }
        val step = (duration / 100).coerceIn(10_000L, 30_000L)
        seekPreview = ((seekPreview ?: player.currentPosition) + direction * step).coerceIn(0L, duration)
    }
    fun handle(key: Key): Boolean {
        if (panel != PlayerPanel.NONE) return false
        if (seekPreview != null) {
            when (key) {
                Key.DirectionLeft, Key.MediaRewind -> preview(-1)
                Key.DirectionRight, Key.MediaFastForward -> preview(1)
                Key.MediaPlay, Key.MediaPlayPause -> finishSeeking(true)
                Key.MediaPause -> { resumeAfterSeek = false; finishSeeking(true) }
                Key.DirectionUp, Key.DirectionDown -> finishSeeking(false)
                else -> return false
            }
            return true
        }
        val hidden = !visible
        val horizontal = key == Key.DirectionLeft || key == Key.DirectionRight
        if (prompt != null) {
            if (horizontal) {
                skipChoice = skipChoice.move(key == Key.DirectionRight)
                return true
            }
            if (key == Key.DirectionUp || key == Key.DirectionDown) return true
        }
        if (horizontal || key == Key.DirectionUp || key == Key.DirectionDown) {
            reveal()
            if (hidden && key == Key.DirectionDown) return true
        }
        when (key) {
            Key.MediaPlayPause -> toggle()
            Key.MediaPlay -> if (!player.playWhenReady || ended) toggle()
            Key.MediaPause -> if (player.playWhenReady && !ended) toggle()
            Key.MediaFastForward -> seek(player.currentPosition + 10_000)
            Key.MediaRewind -> seek(player.currentPosition - 10_000)
            Key.MediaNext -> goTo(next)
            Key.MediaPrevious -> goTo(previous)
            Key.Menu -> if (media.options.hasAlternativePlayers()) panel = PlayerPanel.VOICE else return false
            Key.DirectionLeft, Key.DirectionRight -> {
                val direction = if (key == Key.DirectionLeft) -1 else 1
                when (row) {
                    PlayerRow.TRACK -> preview(direction)
                    PlayerRow.TRANSPORT -> {
                        val target = transportNeighbor(transport, direction > 0, previous != null, next != null)
                        if (target != null) transport = target
                    }
                    PlayerRow.TOOLS -> tool = (tool + direction).coerceIn(transportTools.indices)
                }
            }
            Key.DirectionUp -> row = row.up()
            Key.DirectionDown -> row = row.down()
            else -> return false
        }
        reveal()
        return true
    }
    fun activate() {
        if (panel != PlayerPanel.NONE) return
        if (seekPreview != null) {
            finishSeeking(true)
            return
        }
        if (prompt != null) {
            watchedSegments += prompt
            if (skipChoice == SegmentChoice.SKIP) seek(prompt.endMs)
            else if (!player.playWhenReady) player.play()
            visible = false
            return
        }
        val wasVisible = visible
        reveal()
        if (!wasVisible) return
        when (row) {
            PlayerRow.TRACK -> toggle()
            PlayerRow.TRANSPORT -> when (transport) {
                0 -> toggle()
                1 -> goTo(previous)
                2 -> goTo(next)
            }
            PlayerRow.TOOLS -> {
                panel = transportTools[tool]
                if (panel != PlayerPanel.SPEED) save()
            }
        }
    }

    BackHandler(true) {
        when {
            panel != PlayerPanel.NONE -> panel = PlayerPanel.NONE
            seekPreview != null -> finishSeeking(false)
            prompt != null -> {
                watchedSegments += prompt
                visible = false
            }
            visible -> visible = false
            else -> {
                exiting = true
                onBack()
            }
        }
    }
    Box(Modifier.fillMaxSize().remoteButton(panel == PlayerPanel.NONE, ::handle, ::activate)) {
        AndroidView(
            factory = { ctx ->
                PlayerView(ctx).apply {
                    useController = false
                    descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
                    isFocusable = false
                    isClickable = false
                    this.player = player
                }
            },
            modifier = Modifier.fillMaxSize(),
            onRelease = { it.player = null },
            update = {
                it.keepScreenOn = playing || buffering
                it.resizeMode = when (settings.aspect) {
                    1 -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                    2 -> AspectRatioFrameLayout.RESIZE_MODE_FILL
                    else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
                }
            }
        )
        AnimatedVisibility(!exiting && prompt == null && (visible || panel != PlayerPanel.NONE),
            enter = fadeIn(tween(160)), exit = fadeOut(tween(170))) {
            PlayerControls(media, playing, ended, seekPreview ?: position, duration, buffered, row,
                transport, tool, previous != null, next != null, height ?: actualHeight,
                panel == PlayerPanel.NONE, seekPreview != null)
        }
        if (!exiting && prompt != null && ready) {
            SegmentActions(skipChoice, countdown.takeIf { settings.autoSkip },
                Modifier.align(Alignment.BottomEnd).padding(48.dp))
        }
        media.notice?.let { notice ->
            LaunchedEffect(notice) {
                delay(3_500)
                viewModel.dismissNotice()
            }
            Text(notice, Modifier.align(Alignment.TopCenter).padding(top = 40.dp)
                .background(SmotriTheme.surface, androidx.compose.foundation.shape.RoundedCornerShape(4.dp))
                .padding(horizontal = 24.dp, vertical = 12.dp), color = primaryText, fontSize = 16.sp)
        }
        if (buffering && panel == PlayerPanel.NONE) CircularProgressIndicator(Modifier.align(Alignment.Center).size(48.dp),
            color = SmotriTheme.accent, strokeWidth = 3.dp)
    }
    PlayerMenus(media, panel, { panel = it; reveal() }, settings.speed, height, heights, { option ->
        save()
        viewModel.select(option, player.currentPosition, player.playWhenReady)
    }, {
        height = it
        if (media.streamsByQuality.isEmpty()) viewModel.rememberQuality(media, it)
        else {
            save()
            viewModel.switchStreamQuality(media, it, player.currentPosition, player.playWhenReady)
        }
    }, ::goTo,
        onTestVoices = { viewModel.startVoiceTest() },
        onEndAction = { action ->
            when (action) {
                EndAction.REPLAY -> replay()
                EndAction.NEXT -> goTo(next)
                EndAction.FIRST -> media.episodeNumbers.firstOrNull()?.let { viewModel.load(it, positionMs = 0L) }
                EndAction.EXIT -> {
                    exiting = true
                    onBack()
                }
            }
        })
}
