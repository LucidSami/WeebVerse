package com.weebverse.app.player

import android.app.Activity
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.util.Log
import android.view.LayoutInflater
import android.view.Surface
import android.view.SurfaceView
import android.view.View
import com.weebverse.app.R
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.StreamKey
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.text.Cue
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.TransferListener
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.CacheWriter
import androidx.media3.datasource.cache.ContentMetadata
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlaybackException
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.SeekParameters
import androidx.media3.exoplayer.dash.manifest.DashManifest
import androidx.media3.exoplayer.dash.offline.DashDownloader
import androidx.media3.exoplayer.hls.HlsManifest
import androidx.media3.exoplayer.hls.offline.HlsDownloader
import androidx.media3.exoplayer.hls.playlist.HlsMultivariantPlaylist
import androidx.media3.exoplayer.offline.Downloader
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.MergingMediaSource
import androidx.media3.exoplayer.source.SingleSampleMediaSource
import androidx.media3.exoplayer.text.TextRenderer
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import okhttp3.OkHttpClient
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

@OptIn(UnstableApi::class)
class WeebVerseExoPlayerView(
    private val context: Context,
    private val activityProvider: () -> Activity?,
    messenger: BinaryMessenger,
    viewId: Int,
) : PlatformView, MethodChannel.MethodCallHandler {

    private val playerView: PlayerView = LayoutInflater.from(context)
        .inflate(R.layout.weebverse_exo_player_view, null) as PlayerView

    private val methodChannel = MethodChannel(messenger, "weebverse/exo_player_$viewId")
    private val eventChannel = EventChannel(messenger, "weebverse/exo_player_events_$viewId")
    private var eventSink: EventChannel.EventSink? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private var exoPlayer: ExoPlayer? = null
    private var trackSelector: DefaultTrackSelector? = null
    private var isDisposed = false
    private var lastAppliedFps: Float = 0f

    // Current media session state for seamless dynamic external track attachment & isolated disk cache
    private var currentUrl: String? = null
    @Volatile
    private var currentSessionId: String? = null
    private val sessionGeneration = AtomicLong(0L)
    private var currentHeaders: Map<String, String> = emptyMap()
    private var currentMimeType: String? = null
    private var activeExternalSubtitle: MediaItem.SubtitleConfiguration? = null
    @Volatile
    private var activeExternalSubtitleUri: String? = null
    @Volatile
    private var activeExternalSubtitleOriginalUri: String? = null
    private var activeExternalSubtitleLabel: String? = null
    private var pendingExternalSubtitleUri: String? = null
    private var pendingExternalSubtitleLabel: String? = null
    @Volatile
    private var subtitleOffsetMs: Long = 0L
    private var activeStreamKeysSignature: String = ""
    private var mimeFallbackAttempted = false
    private var subtitleStripFallbackAttempted = false
    private val externalAudios = mutableListOf<Pair<String, String>>() // uri -> label

    private val embeddedTextTracks = mutableMapOf<String, Pair<androidx.media3.common.TrackGroup, Int>>()
    private val embeddedAudioTracks = mutableMapOf<String, Pair<androidx.media3.common.TrackGroup, Int>>()
    private var lastEmittedBottomLines: List<String> = emptyList()
    private var lastEmittedTopLines: List<String> = emptyList()

    // Background bounded episode / rolling movie prefetcher + connectivity recovery state
    private var prefetchCancelled = AtomicBoolean(false)
    private var prefetchAttemptedForCurrentMedia = false
    private var prefetchEligibleForCurrentMedia = false
    @Volatile
    private var isLongMediaPrefetch: Boolean = false
    @Volatile
    private var isRollingPrefetch: Boolean = false
    @Volatile
    private var rollingCachedEndMs: Long = 0L
    @Volatile
    private var currentPlaybackPosMs: Long = 0L
    @Volatile
    private var currentDurationMs: Long = 0L
    @Volatile
    private var activeDownloader: Downloader? = null
    @Volatile
    private var activeCacheWriter: CacheWriter? = null
    private var prefetchThread: Thread? = null
    private val segmentDownloadExecutor: ExecutorService = Executors.newFixedThreadPool(3) { r ->
        Thread(r, "WeebVerseSegDl").apply {
            isDaemon = true
            priority = Thread.NORM_PRIORITY - 1
        }
    }
    @Volatile
    private var prefetchedPercent: Float = 0f
    @Volatile
    private var hadNetworkError: Boolean = false
    @Volatile
    private var isPlayerBuffering: Boolean = false
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    private val applyOffsetRunnable = Runnable {
        if (isDisposed) return@Runnable
        val player = exoPlayer ?: return@Runnable
        try {
            // Re-seek cleanly so SingleSampleMediaPeriod resets its SampleStream and
            // TextRenderer re-indexes subtitle event times with the updated offset.
            val posMs = player.currentPosition.coerceAtLeast(0L)
            lastEmittedBottomLines = emptyList()
            lastEmittedTopLines = emptyList()
            player.seekTo(posMs)
        } catch (t: Throwable) {
            Log.w(TAG, "Failed applying live subtitle offset: ${t.message}")
        }
    }

    private val progressRunnable = object : Runnable {
        override fun run() {
            if (isDisposed) return
            val p = exoPlayer
            if (p != null) {
                maybeStartDeferredPrefetcher(p)
            }
            emitProgress()
            if (p != null &&
                (p.isPlaying ||
                    p.playbackState == Player.STATE_BUFFERING ||
                    (prefetchEligibleForCurrentMedia && prefetchedPercent < 99.9f))
            ) {
                val delayMs = if (p.isPlaying || p.playbackState == Player.STATE_BUFFERING) 250L else 500L
                mainHandler.postDelayed(this, delayMs)
            }
        }
    }

    private fun scheduleProgressUpdates() {
        mainHandler.removeCallbacks(progressRunnable)
        val p = exoPlayer ?: return
        if (!isDisposed &&
            (p.isPlaying ||
                p.playbackState == Player.STATE_BUFFERING ||
                (prefetchEligibleForCurrentMedia && prefetchedPercent < 99.9f))
        ) {
            val delayMs = if (p.isPlaying || p.playbackState == Player.STATE_BUFFERING) 250L else 500L
            mainHandler.postDelayed(progressRunnable, delayMs)
        }
    }

    init {
        ExoVideoCache.onPlayerAttached()
        playerView.useController = false
        playerView.subtitleView?.visibility = View.GONE
        playerView.resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
            }

            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })
        registerNetworkRecoveryCallback()
    }

    override fun getView(): View = playerView

    override fun dispose() {
        if (isDisposed) return
        isDisposed = true
        isPlayerBuffering = false
        mainHandler.removeCallbacks(progressRunnable)
        mainHandler.removeCallbacks(applyOffsetRunnable)
        stopEpisodePrefetcher(joinTimeoutMs = 300L)
        val oldSession = currentSessionId
        currentSessionId = null
        unregisterNetworkRecoveryCallback()
        resetSurfaceFrameRate()
        exoPlayer?.let { p ->
            try {
                p.stop()
                p.release()
            } catch (_: Throwable) {}
        }
        exoPlayer = null
        playerView.player = null
        try {
            segmentDownloadExecutor.shutdownNow()
        } catch (_: Throwable) {}
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
        ExoVideoCache.removeSessionAsync(context, oldSession)
        ExoVideoCache.onPlayerDetached()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (isDisposed) {
            result.success(null)
            return
        }
        when (call.method) {
            "open" -> {
                val url = call.argument<String>("url")
                if (url.isNullOrBlank()) {
                    result.error("INVALID_URL", "Stream URL cannot be empty", null)
                    return
                }
                val headersRaw = call.argument<Map<*, *>>("headers")
                val headers = sanitizeHeaders(headersRaw)
                val startMs = (call.argument<Number>("startMs"))?.toLong() ?: 0L
                val speed = (call.argument<Number>("speed"))?.toFloat() ?: 1.0f
                val resizeMode = (call.argument<Number>("resizeMode"))?.toInt() ?: 0
                val mimeType = call.argument<String>("mimeType")
                val subsRaw = call.argument<List<*>>("subtitles")
                val audiosRaw = call.argument<List<*>>("audios")
                subtitleOffsetMs = ((call.argument<Number>("subtitleOffsetMs"))?.toLong() ?: 0L)
                    .coerceIn(-30_000L, 30_000L)

                openMedia(url, headers, startMs, speed, resizeMode, mimeType, subsRaw, audiosRaw)
                result.success(null)
            }
            "setSubtitleOffset" -> {
                val offsetMs = ((call.argument<Number>("offsetMs"))?.toLong() ?: 0L)
                    .coerceIn(-30_000L, 30_000L)
                applySubtitleOffsetMs(offsetMs)
                result.success(null)
            }
            "play" -> {
                exoPlayer?.playWhenReady = true
                exoPlayer?.play()
                result.success(null)
            }
            "pause" -> {
                exoPlayer?.pause()
                result.success(null)
            }
            "playOrPause" -> {
                exoPlayer?.let { p ->
                    if (p.isPlaying) p.pause() else {
                        p.playWhenReady = true
                        p.play()
                    }
                }
                result.success(null)
            }
            "seek" -> {
                val posMs = (call.argument<Number>("positionMs"))?.toLong() ?: 0L
                val fast = call.argument<Boolean>("fast") ?: false
                exoPlayer?.let { p ->
                    p.setSeekParameters(
                        if (fast) SeekParameters.CLOSEST_SYNC else SeekParameters.EXACT,
                    )
                    p.seekTo(posMs.coerceAtLeast(0L))
                    emitProgress()
                }
                result.success(null)
            }
            "setRate" -> {
                val rate = ((call.argument<Number>("rate"))?.toFloat() ?: 1.0f)
                    .coerceIn(0.1f, 8.0f)
                exoPlayer?.playbackParameters = PlaybackParameters(rate)
                result.success(null)
            }
            "setVolume" -> {
                val volume = ((call.argument<Number>("volume"))?.toFloat() ?: 1.0f)
                    .coerceIn(0f, 1f)
                exoPlayer?.volume = volume
                result.success(null)
            }
            "setResizeMode" -> {
                val mode = (call.argument<Number>("mode"))?.toInt() ?: 0
                applyResizeMode(mode)
                result.success(null)
            }
            "setSubtitle" -> {
                val uri = call.argument<String>("uri") ?: ""
                val language = call.argument<String>("language") ?: ""
                val isUri = call.argument<Boolean>("isUri") ?: false
                val mimeType = call.argument<String>("mimeType")
                val langCode = call.argument<String>("langCode")
                val originalUri = call.argument<String>("originalUri")
                selectSubtitle(uri, language, isUri, mimeType, langCode, originalUri)
                result.success(null)
            }
            "resetSubtitle" -> {
                disableSubtitles()
                result.success(null)
            }
            "setAudio" -> {
                val uri = call.argument<String>("uri") ?: ""
                val isUri = call.argument<Boolean>("isUri") ?: false
                selectAudio(uri, isUri)
                result.success(null)
            }
            "dispose" -> {
                dispose()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun openMedia(
        url: String,
        headers: Map<String, String>,
        startMs: Long,
        speed: Float,
        resizeMode: Int,
        mimeType: String?,
        subsRaw: List<*>?,
        audiosRaw: List<*>?,
    ) {
        enableSeamlessDisplayVrr()
        val previousUrl = currentUrl
        val previousSession = currentSessionId
        stopEpisodePrefetcher(joinTimeoutMs = 250L)
        exoPlayer?.let { old ->
            try {
                old.stop()
                old.release()
            } catch (_: Throwable) {}
        }
        mainHandler.removeCallbacks(applyOffsetRunnable)
        exoPlayer = null
        if (previousSession != null && previousUrl != url) {
            // Release the old player BEFORE evicting its session keys so no span races occur.
            ExoVideoCache.removeSessionAsync(context, previousSession)
            currentSessionId = ExoVideoCache.newSessionId()
            sessionGeneration.incrementAndGet()
        } else if (currentSessionId == null) {
            currentSessionId = ExoVideoCache.newSessionId()
            sessionGeneration.incrementAndGet()
        }
        prefetchedPercent = 0f
        prefetchAttemptedForCurrentMedia = false
        prefetchEligibleForCurrentMedia = false
        activeStreamKeysSignature = ""
        isLongMediaPrefetch = false
        isRollingPrefetch = false
        rollingCachedEndMs = 0L
        currentPlaybackPosMs = startMs.coerceAtLeast(0L)
        currentDurationMs = 0L
        mimeFallbackAttempted = false
        subtitleStripFallbackAttempted = false
        hadNetworkError = false
        isPlayerBuffering = true
        lastEmittedBottomLines = emptyList()
        lastEmittedTopLines = emptyList()

        currentUrl = url
        currentHeaders = headers
        currentMimeType = inferMimeType(url, mimeType)

        activeExternalSubtitle = null
        activeExternalSubtitleUri = null
        activeExternalSubtitleOriginalUri = null
        activeExternalSubtitleLabel = null
        pendingExternalSubtitleUri = null
        pendingExternalSubtitleLabel = null
        if (subsRaw != null) {
            for (item in subsRaw) {
                val map = item as? Map<*, *> ?: continue
                val subUri = (map["uri"] ?: map["file"])?.toString()?.trim() ?: continue
                if (subUri.isEmpty()) continue
                val label = (map["label"] ?: map["title"])?.toString()?.trim() ?: "Subtitle"
                val explicitMime = map["mimeType"]?.toString()?.trim()
                val langCode = map["language"]?.toString()?.trim()
                val origUri = map["originalUri"]?.toString()?.trim() ?: subUri
                activeExternalSubtitle = buildSubtitleConfig(subUri, label, explicitMime, langCode)
                activeExternalSubtitleUri = subUri
                activeExternalSubtitleOriginalUri = origUri
                activeExternalSubtitleLabel = label
                pendingExternalSubtitleUri = subUri
                pendingExternalSubtitleLabel = label
                break
            }
        }

        externalAudios.clear()
        if (audiosRaw != null) {
            for (item in audiosRaw) {
                val map = item as? Map<*, *> ?: continue
                val audioUri = (map["uri"] ?: map["file"])?.toString()?.trim() ?: continue
                if (audioUri.isEmpty()) continue
                val label = (map["label"] ?: map["title"])?.toString()?.trim() ?: "Audio"
                if (externalAudios.none { it.first == audioUri }) {
                    externalAudios.add(audioUri to label)
                }
            }
        }

        val isLocalhost = isLocalhostUrl(url)
        val effectiveHeaders = if (isLocalhost) {
            headers.filterKeys { !it.equals("Accept-Encoding", ignoreCase = true) }
        } else {
            headers
        }

        val mediaSourceFactory = buildMediaSourceFactory(isLocalhost, effectiveHeaders)

        // Prioritize time thresholds with a generous 2-minute forward buffer so both
        // anime episodes and long movies/series stream seamlessly without rebuffering.
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                20_000,   // minBufferMs
                90_000,   // maxBufferMs (RAM buffer; aggressive full-episode cache lives on disk)
                1_500,    // bufferForPlaybackMs
                2_500,    // bufferForPlaybackAfterRebufferMs
            )
            .setTargetBufferBytes(67_108_864) // 64 MB RAM cap
            .setPrioritizeTimeOverSizeThresholds(true)
            .setBackBuffer(30_000, true)
            .build()

        val selector = DefaultTrackSelector(context).apply {
            setParameters(
                buildUponParameters()
                    .setAllowVideoMixedMimeTypeAdaptiveness(true)
                    .setAllowVideoNonSeamlessAdaptiveness(true)
                    .setAllowAudioMixedMimeTypeAdaptiveness(true)
                    .setSelectUndeterminedTextLanguage(true)
                    .build(),
            )
        }
        trackSelector = selector

        val renderersFactory = PureHwRenderersFactory(
            context,
            subtitleOffsetUsProvider = { subtitleOffsetMs * 1000L },
        )
        val player = ExoPlayer.Builder(context, renderersFactory)
            .setTrackSelector(selector)
            .setLoadControl(loadControl)
            .setMediaSourceFactory(mediaSourceFactory)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
                    .build(),
                true,
            )
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .setVideoChangeFrameRateStrategy(C.VIDEO_CHANGE_FRAME_RATE_STRATEGY_ONLY_IF_SEAMLESS)
            .build()

        exoPlayer = player
        playerView.player = player
        applyResizeMode(resizeMode)

        attachPlayerListeners(player)

        val mediaSource = buildCompositeMediaSource(
            mediaSourceFactory,
            url,
            currentMimeType,
            activeExternalSubtitle,
            externalAudios,
        )
        player.setMediaSource(mediaSource, startMs.coerceAtLeast(0L))
        player.playbackParameters = PlaybackParameters(speed.coerceIn(0.1f, 8.0f))
        player.prepare()
        player.playWhenReady = true

        mainHandler.removeCallbacks(progressRunnable)
        emitProgress()
        scheduleProgressUpdates()
    }

    private fun attachPlayerListeners(player: ExoPlayer) {
        player.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                if (isDisposed) return
                val buffering = playbackState == Player.STATE_BUFFERING
                isPlayerBuffering = buffering
                val completed = playbackState == Player.STATE_ENDED
                if (playbackState == Player.STATE_READY) {
                    applyDetectedVideoFrameRate(player)
                    maybeStartDeferredPrefetcher(player)
                }
                emitProgress()
                emitState(
                    isPlaying = player.isPlaying,
                    isBuffering = buffering,
                    isCompleted = completed,
                    speed = player.playbackParameters.speed,
                )
                scheduleProgressUpdates()
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                if (isDisposed) return
                emitProgress()
                emitState(
                    isPlaying = isPlaying,
                    isBuffering = player.playbackState == Player.STATE_BUFFERING,
                    isCompleted = player.playbackState == Player.STATE_ENDED,
                    speed = player.playbackParameters.speed,
                )
                scheduleProgressUpdates()
            }

            override fun onPlaybackParametersChanged(playbackParameters: PlaybackParameters) {
                if (isDisposed) return
                emitState(
                    isPlaying = player.isPlaying,
                    isBuffering = player.playbackState == Player.STATE_BUFFERING,
                    isCompleted = player.playbackState == Player.STATE_ENDED,
                    speed = playbackParameters.speed,
                )
            }

            override fun onTracksChanged(tracks: Tracks) {
                if (isDisposed) return
                applyDetectedVideoFrameRate(player)
                val pendingUri = pendingExternalSubtitleUri
                val pendingLabel = pendingExternalSubtitleLabel
                if (!pendingUri.isNullOrBlank()) {
                    val textGroups = tracks.groups.filter { it.type == C.TRACK_TYPE_TEXT }
                    // First pass: exact id/uri match so sidecar files never lose to an embedded "English" track.
                    val matched = textGroups.firstNotNullOfOrNull { group ->
                        (0 until group.length).firstOrNull { idx ->
                            val fmt = group.getTrackFormat(idx)
                            fmt.id == pendingUri ||
                                fmt.id?.endsWith(pendingUri) == true ||
                                (!fmt.id.isNullOrBlank() && pendingUri.endsWith(fmt.id!!))
                        }?.let { idx -> group.mediaTrackGroup to idx }
                    } ?: if (!pendingLabel.isNullOrBlank()) {
                        textGroups.firstNotNullOfOrNull { group ->
                            (0 until group.length).firstOrNull { idx ->
                                group.getTrackFormat(idx).label.equals(pendingLabel, ignoreCase = true)
                            }?.let { idx -> group.mediaTrackGroup to idx }
                        }
                    } else {
                        null
                    }
                    if (matched != null) {
                        Log.d(TAG, "Selected external subtitle track: $pendingUri ($pendingLabel)")
                        pendingExternalSubtitleUri = null
                        pendingExternalSubtitleLabel = null
                        trackSelector?.let { sel ->
                            sel.parameters = sel.buildUponParameters()
                                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                                .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                                .addOverride(TrackSelectionOverride(matched.first, matched.second))
                                .build()
                        }
                    } else if (activeExternalSubtitle != null) {
                        trackSelector?.let { sel ->
                            sel.parameters = sel.buildUponParameters()
                                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                                .build()
                        }
                    }
                }
                if (prefetchEligibleForCurrentMedia) {
                    val effectiveMime = resolvedStreamMimeType(player)
                    val isSegmentManifest =
                        effectiveMime == MimeTypes.APPLICATION_M3U8 || effectiveMime == MimeTypes.APPLICATION_MPD
                    if (isSegmentManifest && !isSingleVariantPlaylist(player)) {
                        val newKeys = extractSelectedStreamKeys(player)
                        val newSig = newKeys.joinToString(",") { "${it.periodIndex}:${it.groupIndex}:${it.streamIndex}" }
                        if (newKeys.isNotEmpty() && newSig != activeStreamKeysSignature) {
                            val url = currentUrl
                            val sessionId = currentSessionId
                            if (url != null && sessionId != null && !isLocalhostUrl(url)) {
                                activeStreamKeysSignature = newSig
                                Log.d(TAG, "Stream track selection changed; re-targeting prefetcher: $newSig")
                                startEpisodePrefetcher(
                                    url,
                                    sessionId,
                                    effectiveMime,
                                    currentHeaders,
                                    isLongMediaPrefetch,
                                    newKeys,
                                )
                            }
                        }
                    }
                }
                emitTracks(tracks)
            }

            override fun onVideoSizeChanged(videoSize: androidx.media3.common.VideoSize) {
                if (isDisposed) return
                applyDetectedVideoFrameRate(player)
            }

            override fun onRenderedFirstFrame() {
                if (isDisposed) return
                applyDetectedVideoFrameRate(player)
            }

            override fun onCues(cueGroup: CueGroup) {
                if (isDisposed) return
                val bottomSet = LinkedHashSet<String>()
                val topSet = LinkedHashSet<String>()

                for (cue in cueGroup.cues) {
                    val raw = cue.text?.toString() ?: continue
                    if (raw.isBlank()) continue
                    val isTopAligned =
                        (cue.lineType == Cue.LINE_TYPE_FRACTION &&
                            cue.line != Cue.DIMEN_UNSET &&
                            cue.line < 0.35f) ||
                            TOP_ALIGN_TAG_REGEX.containsMatchIn(raw)
                    val cleaned = cleanCueLines(raw)
                    if (cleaned.isEmpty()) continue
                    val target = if (isTopAligned) topSet else bottomSet
                    target.addAll(cleaned)
                }

                if (topSet.isNotEmpty() && bottomSet.isNotEmpty()) {
                    bottomSet.removeAll(topSet)
                }

                val bottomLines = bottomSet.toList()
                val topLines = topSet.toList()
                if (bottomLines == lastEmittedBottomLines && topLines == lastEmittedTopLines) {
                    return
                }
                lastEmittedBottomLines = bottomLines
                lastEmittedTopLines = topLines
                eventSink?.success(
                    mapOf(
                        "type" to "cues",
                        "lines" to bottomLines,
                        "topLines" to topLines,
                    ),
                )
            }

            override fun onPlayerError(error: PlaybackException) {
                if (isDisposed) return
                val url = currentUrl
                val pos = player.currentPosition.coerceAtLeast(currentPlaybackPosMs).coerceAtLeast(0L)
                val wasPlaying = player.playWhenReady
                val code = error.errorCode
                val isParsingErr = code == PlaybackException.ERROR_CODE_PARSING_MANIFEST_MALFORMED ||
                    code == PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED ||
                    code == PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED ||
                    code == PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED
                val isIoErr = (error as? ExoPlaybackException)?.type == ExoPlaybackException.TYPE_SOURCE ||
                    (code in 2000..2999)
                val causeText = generateSequence<Throwable>(error) { it.cause }
                    .take(6)
                    .mapNotNull { it.message }
                    .joinToString(" ")

                val isSubSpecificError =
                    causeText.contains("Subtitle", ignoreCase = true) ||
                        causeText.contains("Clipping", ignoreCase = true) ||
                        causeText.contains("Merging", ignoreCase = true) ||
                        causeText.contains("SingleSample", ignoreCase = true) ||
                        causeText.contains("Subrip", ignoreCase = true) ||
                        causeText.contains("Webvtt", ignoreCase = true) ||
                        causeText.contains("Ssa", ignoreCase = true) ||
                        causeText.contains("Ttml", ignoreCase = true) ||
                        (activeExternalSubtitleUri != null &&
                            causeText.contains(activeExternalSubtitleUri!!, ignoreCase = true))

                // Recovery 1: strip broken external subtitle ONLY on subtitle-related failures
                // (never discard a healthy subtitle due to an unrelated video CDN IO error).
                if (url != null && activeExternalSubtitle != null && !subtitleStripFallbackAttempted &&
                    (isSubSpecificError || isParsingErr)
                ) {
                    val failedSubUri = activeExternalSubtitleUri
                    val failedOriginalUri = activeExternalSubtitleOriginalUri ?: failedSubUri
                    Log.w(TAG, "External subtitle error ($failedOriginalUri): $causeText")
                    subtitleStripFallbackAttempted = true
                    activeExternalSubtitle = null
                    activeExternalSubtitleUri = null
                    activeExternalSubtitleOriginalUri = null
                    activeExternalSubtitleLabel = null
                    pendingExternalSubtitleUri = null
                    pendingExternalSubtitleLabel = null
                    try {
                        val isLocalhost = isLocalhostUrl(url)
                        val effectiveHeaders = if (isLocalhost) {
                            currentHeaders.filterKeys { !it.equals("Accept-Encoding", ignoreCase = true) }
                        } else {
                            currentHeaders
                        }
                        val factory = buildMediaSourceFactory(isLocalhost, effectiveHeaders)
                        val source = buildCompositeMediaSource(
                            factory,
                            url,
                            currentMimeType,
                            null,
                            externalAudios,
                        )
                        player.setMediaSource(source, pos)
                        player.prepare()
                        player.playWhenReady = wasPlaying
                    } catch (recoverErr: Throwable) {
                        Log.e(TAG, "Failed recovering playback after stripping subtitle: ${recoverErr.message}")
                    }
                    eventSink?.success(
                        mapOf(
                            "type" to "subtitleError",
                            "uri" to (failedSubUri ?: ""),
                            "originalUri" to (failedOriginalUri ?: ""),
                            "reason" to causeText.ifBlank { error.errorCodeName },
                        ),
                    )
                    return
                }

                // Recovery 2: retry once without explicit MIME (or try HLS if extensionless)
                if (url != null && !mimeFallbackAttempted && isParsingErr) {
                    mimeFallbackAttempted = true
                    currentMimeType = if (currentMimeType != null) null else MimeTypes.APPLICATION_M3U8
                    try {
                        val isLocalhost = isLocalhostUrl(url)
                        val effectiveHeaders = if (isLocalhost) {
                            currentHeaders.filterKeys { !it.equals("Accept-Encoding", ignoreCase = true) }
                        } else {
                            currentHeaders
                        }
                        val factory = buildMediaSourceFactory(isLocalhost, effectiveHeaders)
                        val source = buildCompositeMediaSource(
                            factory,
                            url,
                            currentMimeType,
                            activeExternalSubtitle,
                            externalAudios,
                        )
                        player.setMediaSource(source, pos)
                        player.prepare()
                        player.playWhenReady = wasPlaying
                        return
                    } catch (recoverErr: Throwable) {
                        Log.e(TAG, "Failed MIME fallback recovery: ${recoverErr.message}")
                    }
                }

                val isRendererErr = (error as? ExoPlaybackException)?.type == ExoPlaybackException.TYPE_RENDERER ||
                    code == PlaybackException.ERROR_CODE_DECODER_INIT_FAILED ||
                    code == PlaybackException.ERROR_CODE_DECODING_FAILED ||
                    code == PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED ||
                    code == PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES ||
                    code == PlaybackException.ERROR_CODE_AUDIO_TRACK_INIT_FAILED ||
                    code == PlaybackException.ERROR_CODE_AUDIO_TRACK_WRITE_FAILED ||
                    code == PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED ||
                    code == PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED ||
                    code == PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED ||
                    code == PlaybackException.ERROR_CODE_PARSING_MANIFEST_MALFORMED
                if (!isRendererErr) {
                    hadNetworkError = true
                    isPlayerBuffering = false
                    emitState(
                        isPlaying = false,
                        isBuffering = false,
                        isCompleted = false,
                        speed = player.playbackParameters.speed,
                    )
                }
                eventSink?.success(
                    mapOf(
                        "type" to "error",
                        "code" to error.errorCodeName,
                        "message" to (error.localizedMessage ?: error.message ?: "Playback error"),
                        "isRendererError" to isRendererErr,
                    ),
                )
            }
        })
    }

    private fun isSubtitleLoad(uri: String): Boolean {
        val clean = uri.trim()
        if (clean.isEmpty()) return false
        if (clean == activeExternalSubtitleUri) return true
        val path = clean.lowercase().substringBefore('#').substringBefore('?')
        return path.endsWith(".vtt") ||
            path.endsWith(".webvtt") ||
            path.endsWith(".srt") ||
            path.endsWith(".ass") ||
            path.endsWith(".ssa") ||
            path.endsWith(".ttml") ||
            path.endsWith(".dfxp") ||
            path.endsWith(".xml") ||
            path.endsWith(".sbv")
    }

    private fun buildMediaSourceFactory(
        isLocalhost: Boolean,
        headers: Map<String, String>,
    ): DefaultMediaSourceFactory {
        val dataSourceFactory = buildDataSourceFactory(isLocalhost, headers)
        return DefaultMediaSourceFactory(dataSourceFactory).apply {
            // Route subtitle decoding through TextRenderer + SafeOffsetSubtitleDecoderFactory
            // so malformed subtitles never crash playback and live offset changes apply cleanly.
            experimentalParseSubtitlesDuringExtraction(false)
            setLoadErrorHandlingPolicy(object : DefaultLoadErrorHandlingPolicy(8) {
                override fun getMinimumLoadableRetryCount(dataType: Int): Int {
                    return if (dataType == C.DATA_TYPE_MEDIA_PROGRESSIVE_LIVE) 3 else 6
                }

                override fun getRetryDelayMsFor(
                    loadErrorInfo: LoadErrorHandlingPolicy.LoadErrorInfo,
                ): Long {
                    if (isSubtitleLoad(loadErrorInfo.loadEventInfo.uri.toString())) {
                        return if (loadErrorInfo.errorCount >= 2) C.TIME_UNSET else 500L
                    }
                    if (isLocalhost) {
                        return (loadErrorInfo.errorCount * 500L).coerceAtMost(3000L)
                    }
                    val shift = (loadErrorInfo.errorCount - 1).coerceIn(0, 3)
                    return (1000L shl shift).coerceAtMost(8000L)
                }
            })
        }
    }

    private fun buildCompositeMediaSource(
        mediaSourceFactory: DefaultMediaSourceFactory,
        url: String,
        mimeType: String?,
        activeSub: MediaItem.SubtitleConfiguration?,
        audios: List<Pair<String, String>>,
    ): MediaSource {
        val mainItem = buildMediaItem(url, mimeType, emptyList())
        val mainSource = mediaSourceFactory.createMediaSource(mainItem)
        val sources = mutableListOf<MediaSource>(mainSource)
        if (activeSub != null) {
            try {
                val isLocalhost = isLocalhostUrl(url)
                val effectiveHeaders = if (isLocalhost) {
                    currentHeaders.filterKeys { !it.equals("Accept-Encoding", ignoreCase = true) }
                } else {
                    currentHeaders
                }
                val subDataSourceFactory = buildDataSourceFactory(isLocalhost, effectiveHeaders)
                val subSource = SingleSampleMediaSource.Factory(subDataSourceFactory)
                    .setTrackId(activeSub.id ?: activeSub.uri.toString())
                    .setTreatLoadErrorsAsEndOfStream(true)
                    .createMediaSource(activeSub, C.TIME_UNSET)
                sources.add(subSource)
            } catch (t: Throwable) {
                Log.w(TAG, "Skipping broken external subtitle source: ${t.message}")
            }
        }
        for ((audioUri, _) in audios) {
            try {
                val audioMime = inferMimeType(audioUri, null)
                val audioItemBuilder = MediaItem.Builder()
                    .setUri(Uri.parse(audioUri))
                    .setMediaId(audioUri)
                if (!audioMime.isNullOrBlank()) {
                    audioItemBuilder.setMimeType(audioMime)
                }
                sources.add(mediaSourceFactory.createMediaSource(audioItemBuilder.build()))
            } catch (t: Throwable) {
                Log.w(TAG, "Skipping invalid external audio source $audioUri: ${t.message}")
            }
        }
        return if (sources.size == 1) mainSource else MergingMediaSource(false, false, *sources.toTypedArray())
    }

    private fun buildMediaItem(
        url: String,
        mimeType: String?,
        subs: List<MediaItem.SubtitleConfiguration>,
        streamKeys: List<StreamKey> = emptyList(),
    ): MediaItem {
        val builder = MediaItem.Builder().setUri(Uri.parse(url))
        if (!mimeType.isNullOrBlank()) {
            builder.setMimeType(mimeType)
        }
        if (subs.isNotEmpty()) {
            builder.setSubtitleConfigurations(subs)
        }
        if (streamKeys.isNotEmpty()) {
            builder.setStreamKeys(streamKeys)
        }
        return builder.build()
    }

    private fun sniffLocalSubtitleMime(uri: String): String? {
        return try {
            val parsed = Uri.parse(uri)
            val path = if (parsed.scheme.equals("file", ignoreCase = true)) parsed.path else uri
            if (path.isNullOrBlank()) return null
            val file = java.io.File(path)
            if (!file.exists() || !file.isFile) return null
            val buf = ByteArray(512)
            val read = file.inputStream().use { it.read(buf) }
            if (read <= 0) return null
            val head = String(buf, 0, read, Charsets.UTF_8).trimStart('\uFEFF').trim()
            val upper = head.uppercase()
            when {
                upper.contains("WEBVTT") -> MimeTypes.TEXT_VTT
                upper.contains("[SCRIPT INFO]") || upper.contains("[EVENTS]") || upper.contains("DIALOGUE:") -> MimeTypes.TEXT_SSA
                upper.contains("<TT") -> MimeTypes.APPLICATION_TTML
                else -> MimeTypes.APPLICATION_SUBRIP
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun buildSubtitleConfig(
        uri: String,
        label: String,
        explicitMimeType: String? = null,
        language: String? = null,
    ): MediaItem.SubtitleConfiguration {
        val cleanPath = uri.lowercase().substringBefore('#').substringBefore('?')
        val mime = when {
            !explicitMimeType.isNullOrBlank() -> explicitMimeType.trim()
            cleanPath.endsWith(".vtt") || cleanPath.endsWith(".webvtt") -> MimeTypes.TEXT_VTT
            cleanPath.endsWith(".ass") || cleanPath.endsWith(".ssa") -> MimeTypes.TEXT_SSA
            cleanPath.endsWith(".ttml") || cleanPath.endsWith(".dfxp") || cleanPath.endsWith(".xml") -> MimeTypes.APPLICATION_TTML
            cleanPath.endsWith(".srt") || cleanPath.endsWith(".sbv") -> MimeTypes.APPLICATION_SUBRIP
            uri.startsWith("file://", ignoreCase = true) -> sniffLocalSubtitleMime(uri) ?: MimeTypes.APPLICATION_SUBRIP
            else -> MimeTypes.APPLICATION_SUBRIP
        }
        val cleanLabel = label.ifBlank { "Subtitle" }
        val builder = MediaItem.SubtitleConfiguration.Builder(Uri.parse(uri))
            .setId(uri)
            .setMimeType(mime)
            .setLabel(cleanLabel)
            .setRoleFlags(C.ROLE_FLAG_SUBTITLE)
            .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
        if (!language.isNullOrBlank()) {
            builder.setLanguage(language.trim())
        }
        return builder.build()
    }

    private fun buildHttpFactory(
        isLocalhost: Boolean,
        headers: Map<String, String>,
    ): OkHttpDataSource.Factory {
        val client = sharedHttpClient.newBuilder()
            .connectTimeout(if (isLocalhost) 15L else 25L, TimeUnit.SECONDS)
            .readTimeout(if (isLocalhost) 120L else 45L, TimeUnit.SECONDS)
            .writeTimeout(30L, TimeUnit.SECONDS)
            .addNetworkInterceptor { chain ->
                val req = chain.request()
                val activeSub = activeExternalSubtitleUri
                // Only strip video headers for the EXACT external subtitle URL (never by host,
                // because redirected video segments may share the same CDN host).
                if (activeSub != null &&
                    !activeSub.startsWith("file://", ignoreCase = true) &&
                    req.url.toString() == activeSub
                ) {
                    val videoHost = currentUrl?.let { runCatching { Uri.parse(it).host }.getOrNull() }
                    val subHost = req.url.host
                    if (!videoHost.isNullOrBlank() && !videoHost.equals(subHost, ignoreCase = true)) {
                        val cleanedReq = req.newBuilder()
                            .removeHeader("Referer")
                            .removeHeader("Origin")
                            .removeHeader("Cookie")
                            .build()
                        return@addNetworkInterceptor chain.proceed(cleanedReq)
                    }
                }
                chain.proceed(req)
            }
            .build()

        return OkHttpDataSource.Factory(client).apply {
            if (headers.isNotEmpty()) {
                setDefaultRequestProperties(headers)
            }
        }
    }

    private fun buildCacheDataSourceFactory(
        headers: Map<String, String>,
        sessionId: String? = currentSessionId,
        httpFactory: OkHttpDataSource.Factory? = null,
    ): CacheDataSource.Factory {
        val upstream = httpFactory ?: buildHttpFactory(false, headers)
        val factory = CacheDataSource.Factory()
            .setCache(ExoVideoCache.getInstance(context))
            .setUpstreamDataSourceFactory(DefaultDataSource.Factory(context, upstream))
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
        if (!sessionId.isNullOrBlank()) {
            factory.setCacheKeyFactory(ExoVideoCache.cacheKeyFactory(sessionId))
        }
        return factory
    }

    private fun buildDataSourceFactory(
        isLocalhost: Boolean,
        headers: Map<String, String>,
    ): DataSource.Factory {
        val httpFactory = buildHttpFactory(isLocalhost, headers)
        val localFactory = DefaultDataSource.Factory(context, httpFactory)
        if (isLocalhost) {
            // Do not double-cache TorrServer localhost streams onto SimpleCache disk.
            return localFactory
        }
        val cacheFactory = buildCacheDataSourceFactory(headers, httpFactory = httpFactory)
        // Route file://, content://, asset://, and data:// straight to DefaultDataSource so
        // pre-fetched local subtitles never hit OkHttpDataSource or pollute SimpleCache.
        return DataSource.Factory {
            object : DataSource {
                private val listeners = CopyOnWriteArrayList<TransferListener>()
                private var active: DataSource? = null

                override fun addTransferListener(transferListener: TransferListener) {
                    listeners.add(transferListener)
                    active?.addTransferListener(transferListener)
                }

                override fun open(dataSpec: DataSpec): Long {
                    val scheme = dataSpec.uri.scheme?.lowercase()
                    val isLocalScheme = scheme == "file" ||
                        scheme == "content" ||
                        scheme == "asset" ||
                        scheme == "data" ||
                        scheme == "rawresource"
                    val ds = if (isLocalScheme) {
                        localFactory.createDataSource()
                    } else {
                        cacheFactory.createDataSource()
                    }
                    listeners.forEach { ds.addTransferListener(it) }
                    active = ds
                    return ds.open(dataSpec)
                }

                override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                    return active?.read(buffer, offset, length) ?: C.RESULT_END_OF_INPUT
                }

                override fun getUri(): Uri? = active?.uri

                override fun getResponseHeaders(): Map<String, List<String>> {
                    return active?.responseHeaders ?: emptyMap()
                }

                override fun close() {
                    try {
                        active?.close()
                    } finally {
                        active = null
                    }
                }
            }
        }
    }

    /**
     * Resolves the effective stream MIME type from explicit/URL inference OR the live
     * parsed manifest so extensionless CloudStream HLS/DASH URLs still trigger segment prefetching.
     */
    private fun resolvedStreamMimeType(player: ExoPlayer?): String? {
        currentMimeType?.let { return it }
        return when (player?.currentManifest) {
            is HlsManifest -> MimeTypes.APPLICATION_M3U8
            is DashManifest -> MimeTypes.APPLICATION_MPD
            else -> null
        }
    }

    private fun isSingleVariantPlaylist(player: ExoPlayer): Boolean {
        val manifest = player.currentManifest
        if (manifest is HlsManifest) {
            val mv = manifest.multivariantPlaylist
            return mv.variants.size <= 1 && mv.audios.size <= 1 && mv.subtitles.size <= 1
        }
        val videoGroups = player.currentTracks.groups
            .filter { it.type == C.TRACK_TYPE_VIDEO }
        if (videoGroups.isEmpty()) return false
        val audioGroups = player.currentTracks.groups
            .filter { it.type == C.TRACK_TYPE_AUDIO }
        val textGroups = player.currentTracks.groups
            .filter { it.type == C.TRACK_TYPE_TEXT }
        return videoGroups.all { it.length <= 1 } &&
            audioGroups.size <= 1 && audioGroups.all { it.length <= 1 } &&
            textGroups.size <= 1 && textGroups.all { it.length <= 1 }
    }

    private fun extractSelectedStreamKeys(player: ExoPlayer): List<StreamKey> {
        val keys = ArrayList<StreamKey>()
        val selectedVideo = player.videoFormat
        val selectedAudio = player.audioFormat
        val selectedTextLang = activeExternalSubtitle?.language
            ?: player.currentTracks.groups
                .filter { it.type == C.TRACK_TYPE_TEXT && it.isSelected }
                .firstNotNullOfOrNull { g ->
                    (0 until g.length).firstOrNull { g.isTrackSelected(it) }?.let { g.getTrackFormat(it).language }
                }
        when (val manifest = player.currentManifest) {
            is HlsManifest -> {
                val mv = manifest.multivariantPlaylist
                if (mv.variants.isNotEmpty()) {
                    var bestIdx = 0
                    if (selectedVideo != null) {
                        val exact = mv.variants.indexOfFirst {
                            (selectedVideo.width > 0 && it.format.width == selectedVideo.width && it.format.height == selectedVideo.height &&
                                (selectedVideo.bitrate <= 0 || it.format.bitrate == selectedVideo.bitrate))
                        }
                        val byRes = if (exact >= 0) exact else mv.variants.indexOfFirst {
                            selectedVideo.height > 0 && it.format.height == selectedVideo.height
                        }
                        val byBitrate = if (byRes >= 0) byRes else if (selectedVideo.bitrate > 0) {
                            mv.variants.indices.minByOrNull { idx ->
                                kotlin.math.abs(mv.variants[idx].format.bitrate - selectedVideo.bitrate)
                            } ?: 0
                        } else 0
                        bestIdx = byBitrate
                    }
                    keys.add(StreamKey(HlsMultivariantPlaylist.GROUP_INDEX_VARIANT, bestIdx))
                }
                if (mv.audios.isNotEmpty()) {
                    val audioIdx = if (selectedAudio != null) {
                        mv.audios.indexOfFirst {
                            (!selectedAudio.language.isNullOrBlank() && it.format.language == selectedAudio.language) ||
                                (!selectedAudio.label.isNullOrBlank() && it.name == selectedAudio.label)
                        }.takeIf { it >= 0 } ?: 0
                    } else 0
                    keys.add(StreamKey(HlsMultivariantPlaylist.GROUP_INDEX_AUDIO, audioIdx))
                }
                if (mv.subtitles.isNotEmpty() && !selectedTextLang.isNullOrBlank()) {
                    val subIdx = mv.subtitles.indexOfFirst {
                        it.format.language.equals(selectedTextLang, ignoreCase = true)
                    }
                    if (subIdx >= 0) {
                        keys.add(StreamKey(HlsMultivariantPlaylist.GROUP_INDEX_SUBTITLE, subIdx))
                    }
                }
            }
            is DashManifest -> {
                for (p in 0 until manifest.periodCount) {
                    val period = manifest.getPeriod(p)
                    for (a in period.adaptationSets.indices) {
                        val set = period.adaptationSets[a]
                        if (set.type == C.TRACK_TYPE_VIDEO && set.representations.isNotEmpty()) {
                            val rIdx = if (selectedVideo != null) {
                                set.representations.indexOfFirst {
                                    (!selectedVideo.id.isNullOrBlank() && it.format.id == selectedVideo.id) ||
                                        (selectedVideo.height > 0 && it.format.height == selectedVideo.height)
                                }.takeIf { it >= 0 } ?: 0
                            } else 0
                            keys.add(StreamKey(p, a, rIdx))
                        } else if (set.type == C.TRACK_TYPE_AUDIO && set.representations.isNotEmpty()) {
                            val lang = selectedAudio?.language
                            val matchesSelected = selectedAudio == null ||
                                set.representations.any {
                                    (!selectedAudio.id.isNullOrBlank() && it.format.id == selectedAudio.id) ||
                                        (!lang.isNullOrBlank() && it.format.language.equals(lang, ignoreCase = true))
                                }
                            if (matchesSelected) {
                                val rIdx = if (selectedAudio != null) {
                                    set.representations.indexOfFirst {
                                        (!selectedAudio.id.isNullOrBlank() && it.format.id == selectedAudio.id) ||
                                            (!lang.isNullOrBlank() && it.format.language.equals(lang, ignoreCase = true))
                                    }.takeIf { it >= 0 } ?: 0
                                } else 0
                                keys.add(StreamKey(p, a, rIdx))
                            }
                        } else if (set.type == C.TRACK_TYPE_TEXT &&
                            set.representations.isNotEmpty() &&
                            !selectedTextLang.isNullOrBlank()
                        ) {
                            val rIdx = set.representations.indexOfFirst {
                                it.format.language.equals(selectedTextLang, ignoreCase = true)
                            }
                            if (rIdx >= 0) {
                                keys.add(StreamKey(p, a, rIdx))
                            }
                        }
                    }
                }
            }
        }
        return keys
    }

    private fun maybeStartDeferredPrefetcher(player: ExoPlayer) {
        if (prefetchAttemptedForCurrentMedia || isDisposed) return
        val url = currentUrl ?: return
        val sessionId = currentSessionId ?: return
        if (isLocalhostUrl(url)) return
        if (player.playbackState != Player.STATE_READY) return

        val duration = player.duration.takeIf { it != C.TIME_UNSET && it > 0L } ?: return
        val effectiveMime = resolvedStreamMimeType(player)
        if (currentMimeType == null && effectiveMime != null) {
            currentMimeType = effectiveMime
        }
        val isSegmentManifest =
            effectiveMime == MimeTypes.APPLICATION_M3U8 || effectiveMime == MimeTypes.APPLICATION_MPD
        val singleVariant = !isSegmentManifest || isSingleVariantPlaylist(player)
        val streamKeys = if (isSegmentManifest && !singleVariant) {
            extractSelectedStreamKeys(player)
        } else {
            emptyList()
        }
        if (isSegmentManifest && !singleVariant && streamKeys.isEmpty()) {
            // Avoid downloading every variant simultaneously if manifest isn't ready yet.
            return
        }

        val longMedia = duration > MAX_PREFETCH_DURATION_MS
        prefetchAttemptedForCurrentMedia = true
        prefetchEligibleForCurrentMedia = true
        isLongMediaPrefetch = longMedia
        activeStreamKeysSignature = streamKeys.joinToString(",") { "${it.periodIndex}:${it.groupIndex}:${it.streamIndex}" }
        Log.d(TAG, "Starting aggressive episode prefetcher (mime=$effectiveMime, long=$longMedia, durationMs=$duration, keys=${streamKeys.size})")
        startEpisodePrefetcher(url, sessionId, effectiveMime, currentHeaders, longMedia, streamKeys)
        scheduleProgressUpdates()
    }

    private fun startEpisodePrefetcher(
        url: String,
        sessionId: String,
        mimeType: String?,
        headers: Map<String, String>,
        isLongMedia: Boolean = false,
        streamKeys: List<StreamKey> = emptyList(),
    ) {
        stopEpisodePrefetcher(joinTimeoutMs = 200L)
        val gen = sessionGeneration.get()
        val cancelled = AtomicBoolean(false)
        prefetchCancelled = cancelled
        isRollingPrefetch = false
        rollingCachedEndMs = 0L

        fun shouldStop(): Boolean =
            cancelled.get() || isDisposed || sessionGeneration.get() != gen || currentSessionId != sessionId

        val thread = Thread {
            try {
                // Keep aggressive download throughput high without starving UI/audio threads.
                Process.setThreadPriority(Process.THREAD_PRIORITY_DEFAULT + Process.THREAD_PRIORITY_LESS_FAVORABLE)
            } catch (_: Throwable) {}

            try {
                val cacheFactory = buildCacheDataSourceFactory(headers, sessionId)
                val cache = ExoVideoCache.getInstance(context)
                val availableDisk = ExoVideoCache.availableBytesForPrefetch(context)
                val effectiveMaxBytes = minOf(
                    if (isLongMedia) MAX_LONG_STREAM_PREFETCH_BYTES else MAX_PREFETCH_BYTES,
                    availableDisk,
                )
                if (effectiveMaxBytes < 16L * 1024L * 1024L) {
                    Log.w(TAG, "Skipping episode prefetch: insufficient free disk ($availableDisk bytes available)")
                    return@Thread
                }

                var attempt = 0
                val maxAttempts = 8
                var lastProgressBytes = 0L
                while (!shouldStop() && attempt < maxAttempts) {
                    try {
                        val isSegmentManifest =
                            mimeType == MimeTypes.APPLICATION_M3U8 || mimeType == MimeTypes.APPLICATION_MPD
                        if (isSegmentManifest) {
                            val item = buildMediaItem(url, mimeType, emptyList(), streamKeys)
                            var lastDownloadedBytes = 0L
                            val downloader: Downloader = if (mimeType == MimeTypes.APPLICATION_M3U8) {
                                HlsDownloader(item, cacheFactory, segmentDownloadExecutor)
                            } else {
                                DashDownloader(item, cacheFactory, segmentDownloadExecutor)
                            }
                            activeDownloader = downloader
                            try {
                                downloader.download { contentLength, bytesDownloaded, percentDownloaded ->
                                    if (bytesDownloaded > lastProgressBytes + 512L * 1024L) {
                                        lastProgressBytes = bytesDownloaded
                                        attempt = 0
                                    }
                                    lastDownloadedBytes = bytesDownloaded
                                    if (shouldStop() || bytesDownloaded >= effectiveMaxBytes) {
                                        try { downloader.cancel() } catch (_: Throwable) {}
                                        return@download
                                    }
                                    val pct = if (percentDownloaded >= 0f) {
                                        percentDownloaded.coerceIn(0f, 100f)
                                    } else if (contentLength > 0L) {
                                        ((bytesDownloaded * 100f) / contentLength).coerceIn(0f, 100f)
                                    } else {
                                        prefetchedPercent
                                    }
                                    prefetchedPercent = pct
                                }
                            } finally {
                                activeDownloader = null
                            }
                            if (!shouldStop() && lastDownloadedBytes < effectiveMaxBytes) {
                                prefetchedPercent = 100f
                            }
                            Log.d(TAG, "Segment prefetch finished (bytes=$lastDownloadedBytes, pct=$prefetchedPercent)")
                        } else {
                            val uri = Uri.parse(url)
                            val sessionKey = ExoVideoCache.sessionCacheKey(sessionId, url)
                            val cachedLen = ContentMetadata.getContentLength(cache.getContentMetadata(sessionKey))
                            val useFullCache = !isLongMedia && (cachedLen <= 0L || cachedLen <= effectiveMaxBytes)

                            if (useFullCache) {
                                // Stream directly into SimpleCache until EOF with 256 KB buffer
                                // (no abortive 1-byte Range probe, no pause-cancel churn).
                                val dataSpec = DataSpec.Builder().setUri(uri).build()
                                val dataSource = cacheFactory.createDataSourceForDownloading()
                                var hitCap = false
                                var writer: CacheWriter? = null
                                writer = CacheWriter(
                                    dataSource,
                                    dataSpec,
                                    ByteArray(256 * 1024),
                                ) { requestLength, bytesCached, _ ->
                                    if (bytesCached > lastProgressBytes + 1024L * 1024L) {
                                        lastProgressBytes = bytesCached
                                        attempt = 0
                                    }
                                    if (shouldStop()) {
                                        try { writer?.cancel() } catch (_: Throwable) {}
                                        return@CacheWriter
                                    }
                                    if (bytesCached >= effectiveMaxBytes) {
                                        hitCap = true
                                        try { writer?.cancel() } catch (_: Throwable) {}
                                        return@CacheWriter
                                    }
                                    if (requestLength > 0L) {
                                        val contiguous = cache.getCachedLength(sessionKey, 0L, requestLength)
                                        prefetchedPercent = ((contiguous * 100f) / requestLength).coerceIn(0f, 100f)
                                    }
                                }
                                activeCacheWriter = writer
                                try {
                                    writer.cache()
                                } catch (e: Throwable) {
                                    if (!hitCap) throw e
                                } finally {
                                    activeCacheWriter = null
                                }
                                if (!shouldStop() && !hitCap) {
                                    prefetchedPercent = 100f
                                }
                            } else if (cachedLen > 0L) {
                                // Aggressive rolling chunked prefetcher for very long or >1.8 GB files,
                                // bounded by effectiveMaxBytes to preserve the 512 MB free-disk reserve.
                                isRollingPrefetch = true
                                val dataSource = cacheFactory.createDataSourceForDownloading()
                                var windowStart = 0L
                                var totalWritten = 0L
                                while (!shouldStop() && windowStart < cachedLen && totalWritten < effectiveMaxBytes) {
                                    val durMs = currentDurationMs.coerceAtLeast(1L)
                                    val posMs = currentPlaybackPosMs.coerceIn(0L, durMs)
                                    val estByte = ((posMs.toDouble() / durMs) * cachedLen).toLong()
                                        .coerceIn(0L, cachedLen - 1L)

                                    if (windowStart < estByte - 32L * 1024L * 1024L ||
                                        windowStart > estByte + ROLLING_AHEAD_BYTES
                                    ) {
                                        windowStart = estByte
                                    }
                                    if (windowStart >= estByte + ROLLING_AHEAD_BYTES) {
                                        try { Thread.sleep(750L) } catch (_: InterruptedException) { break }
                                        continue
                                    }

                                    val remainingBudget = (effectiveMaxBytes - totalWritten).coerceAtLeast(0L)
                                    val chunkLen = minOf(ROLLING_CHUNK_BYTES, cachedLen - windowStart, remainingBudget)
                                    if (chunkLen <= 0L) break
                                    val spec = DataSpec.Builder()
                                        .setUri(uri)
                                        .setPosition(windowStart)
                                        .setLength(chunkLen)
                                        .build()
                                    val chunkStart = windowStart
                                    var writer: CacheWriter? = null
                                    var chunkBytes = 0L
                                    writer = CacheWriter(
                                        dataSource,
                                        spec,
                                        ByteArray(256 * 1024),
                                    ) { _, bytesCached, _ ->
                                        chunkBytes = bytesCached
                                        if (shouldStop()) {
                                            try { writer?.cancel() } catch (_: Throwable) {}
                                            return@CacheWriter
                                        }
                                        val contiguousEnd = (chunkStart + bytesCached).coerceAtMost(cachedLen)
                                        rollingCachedEndMs = ((contiguousEnd.toDouble() / cachedLen) * durMs)
                                            .toLong().coerceIn(0L, durMs)
                                    }
                                    activeCacheWriter = writer
                                    try {
                                        writer.cache()
                                    } finally {
                                        activeCacheWriter = null
                                    }
                                    if (shouldStop()) break
                                    totalWritten += chunkBytes.coerceAtLeast(chunkLen)
                                    windowStart += chunkLen
                                    attempt = 0
                                    rollingCachedEndMs = ((windowStart.toDouble() / cachedLen) * durMs)
                                        .toLong().coerceIn(0L, durMs)
                                }
                            }
                        }
                        break
                    } catch (_: InterruptedException) {
                        break
                    } catch (e: Throwable) {
                        Log.w(TAG, "Prefetch attempt ${attempt + 1}/$maxAttempts failed (mime=$mimeType): ${e.message}")
                        activeDownloader = null
                        activeCacheWriter = null
                        if (shouldStop()) break
                        attempt++
                        val shift = (attempt - 1).coerceIn(0, 3)
                        val backoffMs = (750L shl shift).coerceAtMost(6000L)
                        try {
                            Thread.sleep(backoffMs)
                        } catch (_: InterruptedException) {
                            break
                        }
                    }
                }
            } finally {
                // If this prefetcher exited AFTER its session was superseded or disposed,
                // run one final sweep so no late-committing span leaks in SimpleCache.
                if (isDisposed || currentSessionId != sessionId) {
                    ExoVideoCache.removeSessionAsync(context, sessionId)
                }
            }
        }
        thread.isDaemon = true
        thread.name = "WeebVerseEpisodePrefetcher"
        prefetchThread = thread
        thread.start()
    }

    private fun stopEpisodePrefetcher(joinTimeoutMs: Long = 0L) {
        prefetchCancelled.set(true)
        try {
            activeDownloader?.cancel()
        } catch (_: Throwable) {}
        activeDownloader = null
        try {
            activeCacheWriter?.cancel()
        } catch (_: Throwable) {}
        activeCacheWriter = null
        val t = prefetchThread
        prefetchThread = null
        if (t != null) {
            try {
                t.interrupt()
                if (joinTimeoutMs > 0L && t !== Thread.currentThread()) {
                    t.join(joinTimeoutMs)
                }
            } catch (_: Throwable) {}
        }
    }

    private fun registerNetworkRecoveryCallback() {
        if (networkCallback != null) return
        try {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    mainHandler.post {
                        if (isDisposed) return@post
                        val url = currentUrl ?: return@post
                        val player = exoPlayer
                        if (player != null && (hadNetworkError || player.playbackState == Player.STATE_IDLE)) {
                            hadNetworkError = false
                            val pos = player.currentPosition.coerceAtLeast(0L)
                            val wasPlaying = player.playWhenReady
                            player.prepare()
                            player.seekTo(pos)
                            player.playWhenReady = wasPlaying
                        }
                        if (prefetchEligibleForCurrentMedia &&
                            !isLocalhostUrl(url) &&
                            prefetchedPercent < 99.9f &&
                            (prefetchThread == null || prefetchThread?.isAlive != true)
                        ) {
                            val sessionId = currentSessionId ?: return@post
                            val effectiveMime = resolvedStreamMimeType(player)
                            val isSegmentManifest =
                                effectiveMime == MimeTypes.APPLICATION_M3U8 ||
                                    effectiveMime == MimeTypes.APPLICATION_MPD
                            val streamKeys = if (player != null && isSegmentManifest && !isSingleVariantPlaylist(player)) {
                                extractSelectedStreamKeys(player)
                            } else {
                                emptyList()
                            }
                            if (isSegmentManifest && (player == null || (!isSingleVariantPlaylist(player) && streamKeys.isEmpty()))) {
                                return@post
                            }
                            startEpisodePrefetcher(
                                url,
                                sessionId,
                                effectiveMime,
                                currentHeaders,
                                isLongMediaPrefetch,
                                streamKeys,
                            )
                        }
                    }
                }
            }
            cm.registerDefaultNetworkCallback(callback)
            connectivityManager = cm
            networkCallback = callback
        } catch (_: Throwable) {}
    }

    private fun unregisterNetworkRecoveryCallback() {
        try {
            networkCallback?.let { cb ->
                connectivityManager?.unregisterNetworkCallback(cb)
            }
        } catch (_: Throwable) {}
        networkCallback = null
        connectivityManager = null
    }

    private fun applySubtitleOffsetMs(offsetMs: Long) {
        subtitleOffsetMs = offsetMs.coerceIn(-30_000L, 30_000L)
        if (exoPlayer == null) return
        mainHandler.removeCallbacks(applyOffsetRunnable)
        mainHandler.postDelayed(applyOffsetRunnable, 180L)
    }

    private fun selectSubtitle(
        uri: String,
        language: String,
        isUri: Boolean,
        explicitMimeType: String? = null,
        langCode: String? = null,
        originalUri: String? = null,
    ) {
        val player = exoPlayer ?: return
        val selector = trackSelector ?: return

        if (embeddedTextTracks.containsKey(uri)) {
            pendingExternalSubtitleUri = null
            pendingExternalSubtitleLabel = null
            val (group, trackIndex) = embeddedTextTracks[uri]!!
            selector.parameters = selector.buildUponParameters()
                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                .addOverride(TrackSelectionOverride(group, trackIndex))
                .build()
            return
        }

        if (isUri && uri.isNotBlank()) {
            val cleanUri = uri.trim()
            val cleanLang = language.trim()
            val cleanOrig = originalUri?.trim().takeUnless { it.isNullOrEmpty() } ?: cleanUri
            val alreadyActive = activeExternalSubtitle?.uri?.toString() == cleanUri
            if (!alreadyActive && currentUrl != null) {
                val isLocalhost = isLocalhostUrl(currentUrl!!)
                val effectiveHeaders = if (isLocalhost) {
                    currentHeaders.filterKeys { !it.equals("Accept-Encoding", ignoreCase = true) }
                } else {
                    currentHeaders
                }
                val factory = buildMediaSourceFactory(isLocalhost, effectiveHeaders)
                subtitleStripFallbackAttempted = false
                lastEmittedBottomLines = emptyList()
                lastEmittedTopLines = emptyList()
                try {
                    activeExternalSubtitle = buildSubtitleConfig(cleanUri, cleanLang, explicitMimeType, langCode)
                    activeExternalSubtitleUri = cleanUri
                    activeExternalSubtitleOriginalUri = cleanOrig
                    activeExternalSubtitleLabel = cleanLang
                    pendingExternalSubtitleUri = cleanUri
                    pendingExternalSubtitleLabel = cleanLang
                    Log.d(TAG, "Attaching external subtitle: $cleanUri (orig=$cleanOrig, mime=$explicitMimeType)")
                    val pos = player.currentPosition.coerceAtLeast(0L)
                    val wasPlaying = player.playWhenReady
                    val source = buildCompositeMediaSource(
                        factory,
                        currentUrl!!,
                        currentMimeType,
                        activeExternalSubtitle,
                        externalAudios,
                    )
                    selector.parameters = selector.buildUponParameters()
                        .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                        .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                        .build()
                    player.setMediaSource(source, pos)
                    player.prepare()
                    player.playWhenReady = wasPlaying
                } catch (t: Throwable) {
                    Log.e(TAG, "Failed attaching external subtitle $cleanOrig: ${t.message}")
                    activeExternalSubtitle = null
                    activeExternalSubtitleUri = null
                    activeExternalSubtitleOriginalUri = null
                    activeExternalSubtitleLabel = null
                    pendingExternalSubtitleUri = null
                    pendingExternalSubtitleLabel = null
                    eventSink?.success(
                        mapOf(
                            "type" to "subtitleError",
                            "uri" to cleanUri,
                            "originalUri" to cleanOrig,
                            "reason" to (t.message ?: "Subtitle attach failed"),
                        ),
                    )
                }
                return
            }
            pendingExternalSubtitleUri = null
            pendingExternalSubtitleLabel = null

            // Already attached in current MediaSource: re-enable text and select it directly.
            val textGroups = player.currentTracks.groups.filter { it.type == C.TRACK_TYPE_TEXT }
            val matchedGroup = textGroups.firstNotNullOfOrNull { group ->
                (0 until group.length).firstOrNull { idx ->
                    val fmt = group.getTrackFormat(idx)
                    fmt.id == cleanUri ||
                        fmt.id?.endsWith(cleanUri) == true ||
                        (!fmt.id.isNullOrBlank() && cleanUri.endsWith(fmt.id!!))
                }?.let { idx -> group.mediaTrackGroup to idx }
            } ?: if (cleanLang.isNotEmpty()) {
                textGroups.firstNotNullOfOrNull { group ->
                    (0 until group.length).firstOrNull { idx ->
                        group.getTrackFormat(idx).label.equals(cleanLang, ignoreCase = true)
                    }?.let { idx -> group.mediaTrackGroup to idx }
                }
            } else {
                null
            }

            val builder = selector.buildUponParameters()
                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            if (matchedGroup != null) {
                builder.addOverride(TrackSelectionOverride(matchedGroup.first, matchedGroup.second))
            } else if (cleanLang.isNotBlank()) {
                builder.setPreferredTextLanguage(cleanLang)
            }
            selector.parameters = builder.build()
        }
    }

    private fun disableSubtitles() {
        pendingExternalSubtitleUri = null
        val selector = trackSelector ?: return
        selector.parameters = selector.buildUponParameters()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            .build()
        lastEmittedBottomLines = emptyList()
        lastEmittedTopLines = emptyList()
        eventSink?.success(
            mapOf(
                "type" to "cues",
                "lines" to emptyList<String>(),
                "topLines" to emptyList<String>(),
            ),
        )
    }

    private fun selectAudio(uri: String, isUri: Boolean) {
        val player = exoPlayer ?: return
        val selector = trackSelector ?: return
        if (embeddedAudioTracks.containsKey(uri)) {
            val (group, trackIndex) = embeddedAudioTracks[uri]!!
            selector.parameters = selector.buildUponParameters()
                .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, false)
                .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                .addOverride(TrackSelectionOverride(group, trackIndex))
                .build()
            return
        }
        if (isUri && uri.isNotBlank() && currentUrl != null) {
            val cleanUri = uri.trim()
            if (externalAudios.none { it.first == cleanUri }) {
                externalAudios.add(cleanUri to cleanUri.substringAfterLast('/'))
                val isLocalhost = isLocalhostUrl(currentUrl!!)
                val effectiveHeaders = if (isLocalhost) {
                    currentHeaders.filterKeys { !it.equals("Accept-Encoding", ignoreCase = true) }
                } else {
                    currentHeaders
                }
                val factory = buildMediaSourceFactory(isLocalhost, effectiveHeaders)
                val pos = player.currentPosition
                val wasPlaying = player.playWhenReady
                val source = buildCompositeMediaSource(
                    factory,
                    currentUrl!!,
                    currentMimeType,
                    activeExternalSubtitle,
                    externalAudios,
                )
                player.setMediaSource(source, pos)
                player.prepare()
                player.playWhenReady = wasPlaying
            }
            val matched = player.currentTracks.groups
                .asSequence()
                .filter { it.type == C.TRACK_TYPE_AUDIO }
                .firstNotNullOfOrNull { group ->
                    (0 until group.length).firstOrNull { idx ->
                        val fmt = group.getTrackFormat(idx)
                        fmt.id == cleanUri ||
                            externalAudios.any { it.first == cleanUri && fmt.label == it.second }
                    }?.let { idx -> group.mediaTrackGroup to idx }
                }
            if (matched != null) {
                selector.parameters = selector.buildUponParameters()
                    .setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, false)
                    .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                    .addOverride(TrackSelectionOverride(matched.first, matched.second))
                    .build()
            }
        }
    }

    private fun applyResizeMode(mode: Int) {
        playerView.resizeMode = when (mode) {
            1 -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
            2 -> AspectRatioFrameLayout.RESIZE_MODE_FILL
            3 -> AspectRatioFrameLayout.RESIZE_MODE_FIXED_WIDTH
            4 -> AspectRatioFrameLayout.RESIZE_MODE_FIXED_HEIGHT
            else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
        }
    }

    private fun enableSeamlessDisplayVrr() {
        try {
            val window = activityProvider()?.window ?: return
            val attrs = window.attributes
            if (attrs.preferredDisplayModeId != 0) {
                attrs.preferredDisplayModeId = 0
                window.attributes = attrs
            }
        } catch (_: Throwable) {}
    }

    private fun applyDetectedVideoFrameRate(player: ExoPlayer) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val fps = player.videoFormat?.frameRate ?: return
        if (fps <= 0f || kotlin.math.abs(fps - lastAppliedFps) < 0.01f) return
        val surface = (playerView.videoSurfaceView as? SurfaceView)?.holder?.surface ?: return
        if (!surface.isValid) return
        try {
            surface.setFrameRate(
                fps,
                Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE,
                Surface.CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS,
            )
            lastAppliedFps = fps
        } catch (_: Throwable) {}
    }

    private fun resetSurfaceFrameRate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val surface = (playerView.videoSurfaceView as? SurfaceView)?.holder?.surface ?: return
        if (!surface.isValid) return
        try {
            surface.setFrameRate(0f, Surface.FRAME_RATE_COMPATIBILITY_DEFAULT)
            lastAppliedFps = 0f
        } catch (_: Throwable) {}
    }

    private fun emitProgress() {
        val player = exoPlayer ?: return
        val sink = eventSink ?: return
        val posMs = player.currentPosition.coerceAtLeast(0L)
        val duration = player.duration.takeIf { it != C.TIME_UNSET && it > 0 } ?: 0L
        currentPlaybackPosMs = posMs
        if (duration > 0L) {
            currentDurationMs = duration
        }
        val diskBufferedMs = if (isRollingPrefetch) {
            val endMs = rollingCachedEndMs
            if (endMs >= posMs) endMs else 0L
        } else if (duration > 0L && prefetchedPercent > 0f) {
            (duration * (prefetchedPercent / 100f)).toLong().coerceIn(0L, duration)
        } else {
            0L
        }
        val bufferedMs = maxOf(player.bufferedPosition.coerceAtLeast(0L), diskBufferedMs)
        val fps = player.videoFormat?.frameRate?.takeIf { it > 0f } ?: 0f
        sink.success(
            mapOf(
                "type" to "progress",
                "positionMs" to posMs,
                "durationMs" to duration,
                "bufferedMs" to bufferedMs,
                "isPlaying" to player.isPlaying,
                "isBuffering" to (player.playbackState == Player.STATE_BUFFERING),
                "fps" to fps,
            ),
        )
    }

    private fun emitState(
        isPlaying: Boolean,
        isBuffering: Boolean,
        isCompleted: Boolean,
        speed: Float,
    ) {
        eventSink?.success(
            mapOf(
                "type" to "state",
                "isPlaying" to isPlaying,
                "isBuffering" to isBuffering,
                "isCompleted" to isCompleted,
                "speed" to speed,
            ),
        )
    }

    private fun emitTracks(tracks: Tracks) {
        embeddedTextTracks.clear()
        embeddedAudioTracks.clear()

        val subList = mutableListOf<Map<String, String?>>()
        val audioList = mutableListOf<Map<String, String?>>()

        var subCounter = 1
        var audioCounter = 1
        val activeExtId = activeExternalSubtitle?.id
        val activeExtUriNorm = activeExternalSubtitleUri?.trim()?.substringBefore('#')?.lowercase()
        tracks.groups.forEach { group ->
            val mediaTrackGroup = group.mediaTrackGroup
            for (i in 0 until group.length) {
                val format = group.getTrackFormat(i)
                when (group.type) {
                    C.TRACK_TYPE_TEXT -> {
                        val fmtIdNorm = format.id?.trim()?.substringBefore('#')?.lowercase()
                        if ((!activeExtId.isNullOrBlank() && format.id == activeExtId) ||
                            (!activeExtUriNorm.isNullOrBlank() && fmtIdNorm == activeExtUriNorm)
                        ) {
                            continue
                        }
                        val id = (subCounter++).toString()
                        embeddedTextTracks[id] = mediaTrackGroup to i
                        subList.add(
                            mapOf(
                                "id" to id,
                                "title" to (format.label ?: format.language ?: "Subtitle ${subList.size + 1}"),
                                "language" to format.language,
                            ),
                        )
                    }
                    C.TRACK_TYPE_AUDIO -> {
                        val id = (audioCounter++).toString()
                        embeddedAudioTracks[id] = mediaTrackGroup to i
                        audioList.add(
                            mapOf(
                                "id" to id,
                                "title" to (format.label ?: format.language ?: "Audio ${audioList.size + 1}"),
                                "language" to format.language,
                            ),
                        )
                    }
                }
            }
        }

        eventSink?.success(
            mapOf(
                "type" to "tracks",
                "subtitles" to subList,
                "audios" to audioList,
            ),
        )
    }

    private fun sanitizeHeaders(raw: Map<*, *>?): Map<String, String> {
        if (raw == null || raw.isEmpty()) return emptyMap()
        val cleaned = LinkedHashMap<String, String>()
        for ((k, v) in raw) {
            val key = k?.toString()?.trim() ?: continue
            val valStr = v?.toString()?.trim() ?: continue
            if (key.isEmpty() || valStr.isEmpty()) continue
            val existingKey = cleaned.keys.firstOrNull { it.equals(key, ignoreCase = true) }
            if (existingKey != null) cleaned.remove(existingKey)
            cleaned[key] = valStr
        }
        return cleaned
    }

    private fun isLocalhostUrl(url: String): Boolean {
        val host = Uri.parse(url).host?.lowercase() ?: return false
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "0.0.0.0"
    }

    private fun inferMimeType(url: String, explicit: String?): String? {
        if (!explicit.isNullOrBlank()) return explicit
        val lowerPath = (Uri.parse(url).path ?: url).lowercase()
        val lowerUrl = url.lowercase()
        return when {
            lowerPath.endsWith(".m3u8") || lowerUrl.contains(".m3u8") -> MimeTypes.APPLICATION_M3U8
            lowerPath.endsWith(".mpd") || lowerUrl.contains(".mpd") -> MimeTypes.APPLICATION_MPD
            lowerPath.endsWith(".mkv") -> MimeTypes.VIDEO_MATROSKA
            lowerPath.endsWith(".webm") -> MimeTypes.VIDEO_WEBM
            lowerPath.endsWith(".mp4") || lowerPath.endsWith(".m4v") -> MimeTypes.VIDEO_MP4
            else -> null
        }
    }

    private fun cleanCueLines(raw: String): List<String> {
        val withoutTags = raw
            .replace(ASS_DRAWING_SPAN_REGEX, " ")
            .replace(ASS_TAG_REGEX, "")
            .replace(HTML_TAG_REGEX, "")
            .replace(ESCAPED_NEWLINE_REGEX, "\n")
            .replace(ESCAPED_HARD_SPACE_REGEX, " ")
        val decoded = decodeHtmlEntities(withoutTags)
        val out = ArrayList<String>()
        for (part in decoded.split('\n', '\r')) {
            val trimmed = part.trim()
            if (trimmed.isEmpty()) continue
            if (BARE_ASS_DRAWING_LINE_REGEX.matches(trimmed)) continue
            out.add(trimmed)
        }
        return out
    }

    private fun decodeHtmlEntities(input: String): String {
        if (!input.contains('&')) return input
        return input
            .replace("&nbsp;", " ")
            .replace("&#160;", " ")
            .replace("&quot;", "\"")
            .replace("&#34;", "\"")
            .replace("&#39;", "'")
            .replace("&apos;", "'")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&amp;", "&")
    }

    companion object {
        private const val TAG = "WeebVerseExo"
        private const val MAX_PREFETCH_DURATION_MS = 4L * 3_600_000L // 4 hours (covers full movies & episodes)
        private const val MAX_PREFETCH_BYTES = 1_800L * 1024L * 1024L // ~1.8 GB (bounded by free disk & 2 GB SimpleCache)
        private const val MAX_LONG_STREAM_PREFETCH_BYTES = 1_280L * 1024L * 1024L // 1.25 GB cap for >4h streams
        private const val ROLLING_CHUNK_BYTES = 32L * 1024L * 1024L // 32 MB chunks
        private const val ROLLING_AHEAD_BYTES = 512L * 1024L * 1024L // 512 MB aggressive lookahead

        private val sharedHttpClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .retryOnConnectionFailure(true)
                .followRedirects(true)
                .followSslRedirects(true)
                .build()
        }
        private val TOP_ALIGN_TAG_REGEX = Regex("""\{[^}]*\\an[789](?=[\\}])""")
        private val ASS_DRAWING_SPAN_REGEX = Regex(
            """\{[^}]*\\p[1-9]\d*[^}]*\}.*?(?:\{[^}]*\\p0[^}]*\}|$)""",
            setOf(RegexOption.DOT_MATCHES_ALL),
        )
        private val ASS_TAG_REGEX = Regex("""\{[^}]*\}""")
        private val HTML_TAG_REGEX = Regex("""<[^>]*>""")
        private val ESCAPED_NEWLINE_REGEX = Regex("""\\[nN]""")
        private val ESCAPED_HARD_SPACE_REGEX = Regex("""\\h""")
        private val BARE_ASS_DRAWING_LINE_REGEX = Regex(
            """^\s*m\s+-?\d+(?:\.\d+)?\s+-?\d+(?:\.\d+)?(?:\s+[nmlbspc](?:\s+-?\d+(?:\.\d+)?)*)+\s*$""",
            setOf(RegexOption.IGNORE_CASE),
        )
    }
}
