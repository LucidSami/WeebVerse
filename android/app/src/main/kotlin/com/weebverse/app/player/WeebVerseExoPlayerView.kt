package com.weebverse.app.player

import android.app.Activity
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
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
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.text.Cue
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.CacheWriter
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlaybackException
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.SeekParameters
import androidx.media3.exoplayer.dash.offline.DashDownloader
import androidx.media3.exoplayer.hls.offline.HlsDownloader
import androidx.media3.exoplayer.offline.Downloader
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.MergingMediaSource
import androidx.media3.exoplayer.source.SingleSampleMediaSource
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
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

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

    // Current media session state for seamless dynamic external track attachment
    private var currentUrl: String? = null
    private var currentHeaders: Map<String, String> = emptyMap()
    private var currentMimeType: String? = null
    private var activeExternalSubtitle: MediaItem.SubtitleConfiguration? = null
    private var pendingExternalSubtitleUri: String? = null
    private val externalAudios = mutableListOf<Pair<String, String>>() // uri -> label

    private val embeddedTextTracks = mutableMapOf<String, Pair<androidx.media3.common.TrackGroup, Int>>()
    private val embeddedAudioTracks = mutableMapOf<String, Pair<androidx.media3.common.TrackGroup, Int>>()
    private var lastEmittedBottomLines: List<String> = emptyList()
    private var lastEmittedTopLines: List<String> = emptyList()

    // Background bounded episode prefetcher + connectivity recovery state
    private var prefetchCancelled = AtomicBoolean(false)
    private var prefetchAttemptedForCurrentMedia = false
    private var prefetchEligibleForCurrentMedia = false
    @Volatile
    private var activeDownloader: Downloader? = null
    @Volatile
    private var activeCacheWriter: CacheWriter? = null
    private var prefetchThread: Thread? = null
    @Volatile
    private var prefetchedPercent: Float = 0f
    @Volatile
    private var hadNetworkError: Boolean = false
    @Volatile
    private var isPlayerBuffering: Boolean = false
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    private val progressRunnable = object : Runnable {
        override fun run() {
            if (isDisposed) return
            val p = exoPlayer
            if (p != null) {
                maybeStartDeferredPrefetcher(p)
            }
            emitProgress()
            if (p != null && (p.isPlaying || p.playbackState == Player.STATE_BUFFERING)) {
                mainHandler.postDelayed(this, 250L)
            }
        }
    }

    private fun scheduleProgressUpdates() {
        mainHandler.removeCallbacks(progressRunnable)
        val p = exoPlayer ?: return
        if (!isDisposed && (p.isPlaying || p.playbackState == Player.STATE_BUFFERING)) {
            mainHandler.postDelayed(progressRunnable, 250L)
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
        stopEpisodePrefetcher()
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
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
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

                openMedia(url, headers, startMs, speed, resizeMode, mimeType, subsRaw, audiosRaw)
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
                selectSubtitle(uri, language, isUri)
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
        stopEpisodePrefetcher()
        if (previousUrl != null && previousUrl != url) {
            // Evict previous URL asynchronously without stalling the Main Thread.
            ExoVideoCache.removeUrlAsync(context, previousUrl)
        }
        prefetchedPercent = 0f
        prefetchAttemptedForCurrentMedia = false
        prefetchEligibleForCurrentMedia = false
        hadNetworkError = false
        isPlayerBuffering = true
        lastEmittedBottomLines = emptyList()
        lastEmittedTopLines = emptyList()

        currentUrl = url
        currentHeaders = headers
        currentMimeType = inferMimeType(url, mimeType)

        activeExternalSubtitle = null
        pendingExternalSubtitleUri = null
        if (subsRaw != null) {
            for (item in subsRaw) {
                val map = item as? Map<*, *> ?: continue
                val subUri = (map["uri"] ?: map["file"])?.toString()?.trim() ?: continue
                if (subUri.isEmpty()) continue
                val label = (map["label"] ?: map["title"])?.toString()?.trim() ?: "Subtitle"
                activeExternalSubtitle = buildSubtitleConfig(subUri, label)
                pendingExternalSubtitleUri = subUri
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

        val dataSourceFactory = buildDataSourceFactory(isLocalhost, effectiveHeaders)
        val mediaSourceFactory = DefaultMediaSourceFactory(dataSourceFactory).apply {
            setLoadErrorHandlingPolicy(object : DefaultLoadErrorHandlingPolicy(8) {
                override fun getRetryDelayMsFor(
                    loadErrorInfo: LoadErrorHandlingPolicy.LoadErrorInfo,
                ): Long {
                    if (isLocalhost) {
                        return (loadErrorInfo.errorCount * 500L).coerceAtMost(3000L)
                    }
                    val shift = (loadErrorInfo.errorCount - 1).coerceIn(0, 3)
                    return (1000L shl shift).coerceAtMost(8000L)
                }
            })
        }

        // Prioritize time thresholds with a compact 20s back-buffer so high-bitrate
        // 1080p/4K streams never starve forward buffering against a filled back-buffer.
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                15_000,   // minBufferMs
                50_000,   // maxBufferMs
                1_500,    // bufferForPlaybackMs
                2_500,    // bufferForPlaybackAfterRebufferMs
            )
            .setTargetBufferBytes(134_217_728) // 128 MB RAM cap
            .setPrioritizeTimeOverSizeThresholds(true)
            .setBackBuffer(20_000, true)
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

        exoPlayer?.let { old ->
            try {
                old.stop()
                old.release()
            } catch (_: Throwable) {}
        }

        val player = ExoPlayer.Builder(context, PureHwRenderersFactory(context))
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
                if (!pendingUri.isNullOrBlank()) {
                    val matched = tracks.groups
                        .asSequence()
                        .filter { it.type == C.TRACK_TYPE_TEXT }
                        .firstNotNullOfOrNull { group ->
                            (0 until group.length).firstOrNull { idx ->
                                group.getTrackFormat(idx).id == pendingUri
                            }?.let { idx -> group.mediaTrackGroup to idx }
                        }
                    if (matched != null) {
                        pendingExternalSubtitleUri = null
                        trackSelector?.let { sel ->
                            sel.parameters = sel.buildUponParameters()
                                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                                .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                                .addOverride(TrackSelectionOverride(matched.first, matched.second))
                                .build()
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
                val isRendererErr = (error as? ExoPlaybackException)?.type == ExoPlaybackException.TYPE_RENDERER ||
                    error.errorCode == PlaybackException.ERROR_CODE_DECODER_INIT_FAILED ||
                    error.errorCode == PlaybackException.ERROR_CODE_DECODING_FAILED ||
                    error.errorCode == PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED ||
                    error.errorCode == PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES
                if (!isRendererErr) {
                    hadNetworkError = true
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

    private fun buildCompositeMediaSource(
        mediaSourceFactory: DefaultMediaSourceFactory,
        url: String,
        mimeType: String?,
        activeSub: MediaItem.SubtitleConfiguration?,
        audios: List<Pair<String, String>>,
    ): MediaSource {
        // Attach main media without bundling hundreds of sidecar subtitles into
        // DefaultMediaSourceFactory; only the active external subtitle is merged
        // via a fast-failing SingleSampleMediaSource.
        val mainItem = buildMediaItem(url, mimeType, emptyList())
        val mainSource = mediaSourceFactory.createMediaSource(mainItem)
        if (activeSub == null && audios.isEmpty()) return mainSource

        val sources = mutableListOf<MediaSource>(mainSource)
        if (activeSub != null) {
            val subFactory = SingleSampleMediaSource.Factory(
                buildSubtitleDataSourceFactory(activeSub.uri.toString()),
            )
                .setTreatLoadErrorsAsEndOfStream(true)
                .setLoadErrorHandlingPolicy(DefaultLoadErrorHandlingPolicy(1))
            sources.add(subFactory.createMediaSource(activeSub, C.TIME_UNSET))
        }
        for ((audioUri, _) in audios) {
            val audioMime = inferMimeType(audioUri, null)
            val audioItemBuilder = MediaItem.Builder()
                .setUri(Uri.parse(audioUri))
                .setMediaId(audioUri)
            if (!audioMime.isNullOrBlank()) {
                audioItemBuilder.setMimeType(audioMime)
            }
            sources.add(mediaSourceFactory.createMediaSource(audioItemBuilder.build()))
        }
        return MergingMediaSource(true, true, *sources.toTypedArray())
    }

    private fun buildSubtitleDataSourceFactory(subUri: String): OkHttpDataSource.Factory {
        val client = sharedHttpClient.newBuilder()
            .connectTimeout(10L, TimeUnit.SECONDS)
            .readTimeout(15L, TimeUnit.SECONDS)
            .writeTimeout(10L, TimeUnit.SECONDS)
            .build()
        val videoHost = currentUrl?.let { runCatching { Uri.parse(it).host }.getOrNull() }
        val subHost = runCatching { Uri.parse(subUri).host }.getOrNull()
        val sameHost = !videoHost.isNullOrBlank() &&
            !subHost.isNullOrBlank() &&
            videoHost.equals(subHost, ignoreCase = true)
        val headers = if (sameHost) {
            currentHeaders
        } else {
            val ua = currentHeaders.entries
                .firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
                ?.value
                ?: "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36"
            mapOf("User-Agent" to ua)
        }
        return OkHttpDataSource.Factory(client).apply {
            if (headers.isNotEmpty()) {
                setDefaultRequestProperties(headers)
            }
        }
    }

    private fun buildMediaItem(
        url: String,
        mimeType: String?,
        subs: List<MediaItem.SubtitleConfiguration>,
    ): MediaItem {
        val builder = MediaItem.Builder().setUri(Uri.parse(url))
        if (!mimeType.isNullOrBlank()) {
            builder.setMimeType(mimeType)
        }
        if (subs.isNotEmpty()) {
            builder.setSubtitleConfigurations(subs)
        }
        return builder.build()
    }

    private fun buildSubtitleConfig(uri: String, label: String): MediaItem.SubtitleConfiguration {
        val lower = uri.lowercase().substringBefore('?')
        val mime = when {
            lower.endsWith(".vtt") -> MimeTypes.TEXT_VTT
            lower.endsWith(".ass") || lower.endsWith(".ssa") -> MimeTypes.TEXT_SSA
            lower.endsWith(".ttml") -> MimeTypes.APPLICATION_TTML
            else -> MimeTypes.APPLICATION_SUBRIP
        }
        val cleanLabel = label.ifBlank { "Subtitle" }
        return MediaItem.SubtitleConfiguration.Builder(Uri.parse(uri))
            .setId(uri)
            .setMimeType(mime)
            .setLabel(cleanLabel)
            .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
            .build()
    }

    private fun buildHttpFactory(
        isLocalhost: Boolean,
        headers: Map<String, String>,
    ): OkHttpDataSource.Factory {
        val client = sharedHttpClient.newBuilder()
            .connectTimeout(if (isLocalhost) 15L else 25L, TimeUnit.SECONDS)
            .readTimeout(if (isLocalhost) 120L else 45L, TimeUnit.SECONDS)
            .writeTimeout(30L, TimeUnit.SECONDS)
            .build()

        return OkHttpDataSource.Factory(client).apply {
            if (headers.isNotEmpty()) {
                setDefaultRequestProperties(headers)
            }
        }
    }

    private fun buildCacheDataSourceFactory(headers: Map<String, String>): CacheDataSource.Factory {
        return CacheDataSource.Factory()
            .setCache(ExoVideoCache.getInstance(context))
            .setUpstreamDataSourceFactory(buildHttpFactory(false, headers))
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
    }

    private fun buildDataSourceFactory(
        isLocalhost: Boolean,
        headers: Map<String, String>,
    ): DataSource.Factory {
        if (isLocalhost) {
            // Do not double-cache TorrServer localhost streams onto SimpleCache disk.
            return buildHttpFactory(true, headers)
        }
        return buildCacheDataSourceFactory(headers)
    }

    private fun isSingleVariantPlaylist(player: ExoPlayer): Boolean {
        val videoGroups = player.currentTracks.groups
            .filter { it.type == C.TRACK_TYPE_VIDEO }
        if (videoGroups.isEmpty()) return true
        return videoGroups.all { it.length <= 1 }
    }

    private fun maybeStartDeferredPrefetcher(player: ExoPlayer) {
        if (prefetchAttemptedForCurrentMedia || isDisposed) return
        val url = currentUrl ?: return
        if (isLocalhostUrl(url)) return
        if (player.playbackState != Player.STATE_READY || !player.isPlaying) return

        val aheadMs = player.bufferedPosition - player.currentPosition
        if (aheadMs < 10_000L) return

        val duration = player.duration.takeIf { it != C.TIME_UNSET && it > 0L } ?: return
        if (duration > MAX_PREFETCH_DURATION_MS) {
            // Skip full-media background prefetcher for movies and long streams.
            prefetchAttemptedForCurrentMedia = true
            prefetchEligibleForCurrentMedia = false
            return
        }
        if ((currentMimeType == MimeTypes.APPLICATION_M3U8 || currentMimeType == MimeTypes.APPLICATION_MPD) &&
            !isSingleVariantPlaylist(player)
        ) {
            // Skip HlsDownloader/DashDownloader on multi-variant master playlists so all resolutions aren't downloaded.
            prefetchAttemptedForCurrentMedia = true
            prefetchEligibleForCurrentMedia = false
            return
        }

        prefetchAttemptedForCurrentMedia = true
        prefetchEligibleForCurrentMedia = true
        startEpisodePrefetcher(url, currentMimeType, currentHeaders)
    }

    private fun startEpisodePrefetcher(
        url: String,
        mimeType: String?,
        headers: Map<String, String>,
    ) {
        stopEpisodePrefetcher()
        val cancelled = AtomicBoolean(false)
        prefetchCancelled = cancelled

        val thread = Thread {
            try {
                Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            } catch (_: Throwable) {}

            val cacheFactory = buildCacheDataSourceFactory(headers)
            var attempt = 0
            while (!cancelled.get() && !isDisposed && attempt < 4) {
                try {
                    val isSegmentManifest =
                        mimeType == MimeTypes.APPLICATION_M3U8 || mimeType == MimeTypes.APPLICATION_MPD
                    if (isSegmentManifest) {
                        val item = buildMediaItem(url, mimeType, emptyList())
                        val downloader: Downloader = if (mimeType == MimeTypes.APPLICATION_M3U8) {
                            HlsDownloader(item, cacheFactory)
                        } else {
                            DashDownloader(item, cacheFactory)
                        }
                        activeDownloader = downloader
                        downloader.download { contentLength, bytesDownloaded, percentDownloaded ->
                            if (cancelled.get() || isDisposed ||
                                bytesDownloaded >= MAX_PREFETCH_BYTES ||
                                isPlayerBuffering
                            ) {
                                cancelled.set(true)
                                downloader.cancel()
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
                        activeDownloader = null
                        if (!cancelled.get()) {
                            prefetchedPercent = 100f
                        }
                    } else {
                        val dataSpec = DataSpec.Builder().setUri(Uri.parse(url)).build()
                        val dataSource = cacheFactory.createDataSourceForDownloading()
                        var writer: CacheWriter? = null
                        writer = CacheWriter(
                            dataSource,
                            dataSpec,
                            ByteArray(64 * 1024),
                        ) { requestLength, bytesCached, _ ->
                            if (cancelled.get() || isDisposed ||
                                bytesCached >= MAX_PREFETCH_BYTES ||
                                (requestLength > MAX_PREFETCH_BYTES && requestLength != C.LENGTH_UNSET.toLong()) ||
                                isPlayerBuffering
                            ) {
                                cancelled.set(true)
                                try {
                                    writer?.cancel()
                                } catch (_: Throwable) {}
                                return@CacheWriter
                            }
                            if (requestLength > 0L) {
                                prefetchedPercent =
                                    ((bytesCached * 100f) / requestLength).coerceIn(0f, 100f)
                            }
                        }
                        activeCacheWriter = writer
                        writer.cache()
                        activeCacheWriter = null
                        if (!cancelled.get()) {
                            prefetchedPercent = 100f
                        }
                    }
                    break
                } catch (_: InterruptedException) {
                    break
                } catch (_: Throwable) {
                    activeDownloader = null
                    activeCacheWriter = null
                    if (cancelled.get() || isDisposed) break
                    attempt++
                    val shift = (attempt - 1).coerceIn(0, 3)
                    val backoffMs = (1000L shl shift).coerceAtMost(8000L)
                    try {
                        Thread.sleep(backoffMs)
                    } catch (_: InterruptedException) {
                        break
                    }
                }
            }
        }
        thread.isDaemon = true
        thread.name = "WeebVerseEpisodePrefetcher"
        prefetchThread = thread
        thread.start()
    }

    private fun stopEpisodePrefetcher() {
        prefetchCancelled.set(true)
        try {
            activeDownloader?.cancel()
        } catch (_: Throwable) {}
        activeDownloader = null
        try {
            activeCacheWriter?.cancel()
        } catch (_: Throwable) {}
        activeCacheWriter = null
        try {
            prefetchThread?.interrupt()
        } catch (_: Throwable) {}
        prefetchThread = null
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
                            startEpisodePrefetcher(url, currentMimeType, currentHeaders)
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

    private fun selectSubtitle(uri: String, language: String, isUri: Boolean) {
        val player = exoPlayer ?: return
        val selector = trackSelector ?: return

        if (embeddedTextTracks.containsKey(uri)) {
            pendingExternalSubtitleUri = null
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
            val alreadyActive = activeExternalSubtitle?.uri?.toString() == cleanUri
            if (!alreadyActive && currentUrl != null) {
                val isLocalhost = isLocalhostUrl(currentUrl!!)
                val effectiveHeaders = if (isLocalhost) {
                    currentHeaders.filterKeys { !it.equals("Accept-Encoding", ignoreCase = true) }
                } else {
                    currentHeaders
                }
                val factory = DefaultMediaSourceFactory(buildDataSourceFactory(isLocalhost, effectiveHeaders))
                activeExternalSubtitle = buildSubtitleConfig(cleanUri, cleanLang)
                pendingExternalSubtitleUri = cleanUri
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
            } else {
                pendingExternalSubtitleUri = null
            }

            // Prefer exact match in current TrackGroups (by id/uri/label) over truncated language string.
            val matchedGroup = player.currentTracks.groups
                .asSequence()
                .filter { it.type == C.TRACK_TYPE_TEXT }
                .firstNotNullOfOrNull { group ->
                    (0 until group.length).firstOrNull { idx ->
                        val fmt = group.getTrackFormat(idx)
                        fmt.id == cleanUri ||
                            (cleanLang.isNotEmpty() && fmt.label.equals(cleanLang, ignoreCase = true))
                    }?.let { idx -> group.mediaTrackGroup to idx }
                }

            val builder = selector.buildUponParameters()
                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            if (matchedGroup != null) {
                pendingExternalSubtitleUri = null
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
                val factory = DefaultMediaSourceFactory(buildDataSourceFactory(isLocalhost, effectiveHeaders))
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
        val duration = player.duration.takeIf { it != C.TIME_UNSET && it > 0 } ?: 0L
        val diskBufferedMs = if (duration > 0L && prefetchedPercent > 0f) {
            (duration * (prefetchedPercent / 100f)).toLong().coerceAtMost(duration)
        } else {
            0L
        }
        val bufferedMs = maxOf(player.bufferedPosition.coerceAtLeast(0L), diskBufferedMs)
        val fps = player.videoFormat?.frameRate?.takeIf { it > 0f } ?: 0f
        sink.success(
            mapOf(
                "type" to "progress",
                "positionMs" to player.currentPosition.coerceAtLeast(0L),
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
        tracks.groups.forEach { group ->
            val mediaTrackGroup = group.mediaTrackGroup
            for (i in 0 until group.length) {
                val format = group.getTrackFormat(i)
                when (group.type) {
                    C.TRACK_TYPE_TEXT -> {
                        if (!activeExtId.isNullOrBlank() && format.id == activeExtId) {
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
        private const val MAX_PREFETCH_DURATION_MS = 2_700_000L // 45 min
        private const val MAX_PREFETCH_BYTES = 512L * 1024L * 1024L // 512 MB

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
