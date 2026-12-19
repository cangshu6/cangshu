package com.hopeapp

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.View
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.platform.PlatformViewRegistry
import kotlin.math.roundToInt

/**
 * ExoPlayer 內核（Android）：單實例 ExoPlayer＋PlayerView platform view。
 *
 * Protocol 同 iOS/macOS AvPlayerPlugin 一致，Dart 側共用
 * _ChannelKernelHandle：
 * - MethodChannel `duanju/exoplayer`：open/play/pause/seek/setRate/
 *   setVolume/stop/dispose。open 參數 url/headers/startMs/play/
 *   volume(0-1)/rate；同步失敗（空 url）回 error，Dart throw 回退 mpv，
 *   非同步失敗經 event error 回退。
 * - EventChannel `duanju/exoplayer/events`：{type:state, positionMs,
 *   durationMs, bufferMs, playing, buffering, completed, volume(0-100),
 *   rate, videoWidth, videoHeight, audioOnly}／{type:error, message}。
 * - PlatformView `duanju/exoplayer_view`：PlayerView SurfaceView，
 *   useController=false（控制層喺 Flutter），keepScreenOn 綁 isPlaying。
 *
 * 唔起 Media3 MediaSession：現有框架 MediaSession＋PlaybackService FGS
 * （duanju/media）繼續用，唔撞車。投屏維持 Go core cast，唔做
 * CastPlayer（loopback URL 接收端連唔到）。
 */
class ExoPlayerPlugin(private val context: Context) {
    private val handler = Handler(Looper.getMainLooper())
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private var player: ExoPlayer? = null
    private val views = mutableListOf<PlayerView>()

    private var firstFrameRendered = false
    private var tracksKnown = false
    private var hasVideoTrack = false
    private var hasSupportedVideoTrack = false
    private var errorReported = false
    private var generation = 0
    private var openStartMs = 0L

    private val stateTicker = object : Runnable {
        override fun run() {
            emitState()
            handler.postDelayed(this, STATE_INTERVAL_MS)
        }
    }

    private val listener = object : Player.Listener {
        override fun onPlaybackStateChanged(playbackState: Int) {
            updateKeepScreenOn()
            emitState()
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            updateKeepScreenOn()
            emitState()
        }

        override fun onRenderedFirstFrame() {
            firstFrameRendered = true
            emitState()
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            emitState()
        }

        override fun onTracksChanged(tracks: Tracks) {
            // 空 groups 係 prepare 初期，唔好當純音頻誤判。
            if (tracks.groups.isNotEmpty()) tracksKnown = true
            hasVideoTrack = tracks.groups.any { it.type == C.TRACK_TYPE_VIDEO }
            hasSupportedVideoTrack = tracks.groups.any {
                it.type == C.TRACK_TYPE_VIDEO && it.isSupported
            }
            // 有視頻軌但無一條 decoder 支援：唔好等死畫面，即報 error
            // 俾 Dart 回退 mpv。純音頻（無視頻軌）唔係錯誤，照播。
            if (hasVideoTrack && !hasSupportedVideoTrack) {
                // 先停再報：唔停嘅話 Dart 回退 mpv 嗰陣呢邊音頻
                // 仲播緊，雙路出聲。
                player?.pause()
                reportError("exoplayer_error decoder_unsupported")
            }
            emitState()
        }

        override fun onPlayerError(error: PlaybackException) {
            reportError(
                "exoplayer_error ${errorCategory(error)} " +
                    "code=${error.errorCode} ${error.message.orEmpty()}".trim()
            )
            emitState()
        }
    }

    fun register(messenger: BinaryMessenger, registry: PlatformViewRegistry) {
        methodChannel = MethodChannel(messenger, "duanju/exoplayer").also {
            it.setMethodCallHandler(::handle)
        }
        eventChannel = EventChannel(messenger, "duanju/exoplayer/events").also {
            it.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
                    eventSink = sink
                    handler.removeCallbacks(stateTicker)
                    handler.post(stateTicker)
                    emitState()
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                    handler.removeCallbacks(stateTicker)
                }
            })
        }
        registry.registerViewFactory(
            "duanju/exoplayer_view",
            object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(
                    context: Context,
                    viewId: Int,
                    args: Any?
                ): PlatformView = ExoPlatformView(context)
            }
        )
    }

    /** cleanUpFlutterEngine 時叫：釋放 player、channel、view 綁定。 */
    fun dispose() {
        handler.removeCallbacksAndMessages(null)
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        eventSink = null
        releasePlayer()
        views.clear()
    }

    private inner class ExoPlatformView(viewContext: Context) : PlatformView {
        private val playerView = PlayerView(viewContext).apply {
            useController = false
            // Dart 側 OverflowBox 按 videoFit 定尺寸，呢度填滿個盒。
            resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FILL
            setShowBuffering(PlayerView.SHOW_BUFFERING_NEVER)
            keepScreenOn = player?.isPlaying == true
        }

        init {
            views.add(playerView)
            attachToViews()
        }

        override fun getView(): View = playerView

        override fun dispose() {
            views.remove(playerView)
            playerView.player = null
            playerView.keepScreenOn = false
            // 仲有其他 view（例如 PiP 返嚟嘅主頁）要強制重綁：
            // surface 之前綁咗去已 dispose 嗰個 view，剩低 view
            // 嘅 player 指標冇變，唔 force 就永遠黑畫面。
            attachToViews(force = true)
        }
    }

    private fun attachToViews(force: Boolean = false) {
        val current = player
        for (view in views) {
            if (force && view.player === current && current != null) {
                view.player = null
            }
            if (view.player !== current) view.player = current
        }
        updateKeepScreenOn()
    }

    private fun updateKeepScreenOn() {
        // 綁 isPlaying：播緊唔息屏，暫停/播完/出錯即放行。
        val keep = player?.isPlaying == true
        for (view in views) view.keepScreenOn = keep
    }

    private fun ensurePlayer(): ExoPlayer {
        player?.let { return it }
        val created = ExoPlayer.Builder(context)
            .setRenderersFactory(
                DefaultRenderersFactory(context).setEnableDecoderFallback(true)
            )
            .build()
        created.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(C.USAGE_MEDIA)
                .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
                .build(),
            true
        )
        created.setHandleAudioBecomingNoisy(true)
        created.addListener(listener)
        player = created
        attachToViews()
        return created
    }

    private fun releasePlayer() {
        val current = player ?: return
        player = null
        for (view in views) {
            view.player = null
            view.keepScreenOn = false
        }
        current.removeListener(listener)
        current.release()
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "open" -> open(call, result)
            "play" -> {
                // 唔好為咗 play 新建一個空 player（dispose 後 stale 命令）。
                errorReported = false
                player?.play()
                result.success(null)
            }
            "pause" -> {
                player?.pause()
                result.success(null)
            }
            "seek" -> {
                errorReported = false
                val positionMs = (call.argument<Number>("positionMs")?.toLong() ?: 0L)
                    .coerceAtLeast(0L)
                player?.seekTo(positionMs)
                result.success(null)
            }
            "setRate" -> {
                val rate = (call.argument<Number>("rate")?.toFloat() ?: 1f)
                    .coerceIn(0.1f, 8f)
                player?.setPlaybackSpeed(rate)
                emitState()
                result.success(null)
            }
            "setVolume" -> {
                val volume = (call.argument<Number>("volume")?.toFloat() ?: 1f)
                    .coerceIn(0f, 1f)
                player?.volume = volume
                emitState()
                result.success(null)
            }
            "stop" -> {
                stopPlayback()
                result.success(null)
            }
            "dispose" -> {
                // Dart session 結束：釋放 player，下個 session open 時重建。
                generation++
                handler.removeCallbacksAndMessages(null)
                if (eventSink != null) handler.post(stateTicker)
                releasePlayer()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun open(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url").orEmpty()
        if (url.isEmpty()) {
            result.error("exoplayer_open", "empty url", null)
            return
        }
        val rawHeaders = call.argument<Map<*, *>>("headers").orEmpty()
        val headers = rawHeaders.entries.associate { (key, value) ->
            key.toString() to value.toString()
        }.toMutableMap()
        // User-Agent 要經 setUserAgent，唔好俾 defaultRequestProperties
        // 同 factory 預設 UA 打交（邊個贏唔保證）。
        val userAgent = headers.keys.firstOrNull {
            it.equals("User-Agent", ignoreCase = true)
        }?.let { headers.remove(it) }

        // 每集重建 data source factory：headers 係 factory 級設定，
        // 唔重建會串去下一集；defaultRequestProperties 會帶去
        // manifest／分片／AES key 請求。
        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setDefaultRequestProperties(headers)
        if (!userAgent.isNullOrEmpty()) httpFactory.setUserAgent(userAgent)
        val dataSourceFactory = DefaultDataSource.Factory(context, httpFactory)
        val mediaItem = MediaItem.fromUri(url)
        val source = if (isHls(url)) {
            HlsMediaSource.Factory(dataSourceFactory).createMediaSource(mediaItem)
        } else {
            ProgressiveMediaSource.Factory(dataSourceFactory)
                .createMediaSource(mediaItem)
        }

        val exo = ensurePlayer()
        generation++
        val ticket = generation
        firstFrameRendered = false
        tracksKnown = false
        hasVideoTrack = false
        hasSupportedVideoTrack = false
        errorReported = false
        exo.stop()
        exo.clearMediaItems()
        openStartMs =
            (call.argument<Number>("startMs")?.toLong() ?: 0L).coerceAtLeast(0L)
        exo.setMediaSource(source, openStartMs)
        exo.volume = (call.argument<Number>("volume")?.toFloat() ?: 1f)
            .coerceIn(0f, 1f)
        exo.setPlaybackSpeed(
            (call.argument<Number>("rate")?.toFloat() ?: 1f).coerceIn(0.1f, 8f)
        )
        exo.playWhenReady = call.argument<Boolean>("play") ?: false
        exo.prepare()
        scheduleFirstFrameCheck(ticket)
        emitState()
        result.success(null)
    }

    private fun isHls(url: String): Boolean {
        val path = url.substringBefore('?').substringBefore('#').lowercase()
        return path.endsWith(".m3u8") || path.contains(".m3u8/")
    }

    /**
     * 首幀逾時判定：有支援嘅視頻軌、已經 READY/有進度、播緊，
     * 但逾時仍未 render 首幀（軟解黑畫面/綠邊類），報 error 回退。
     * 純音頻（無視頻軌）豁免；仲 buffering 就交 Dart 12 秒
     * no-picture watchdog，唔重複報。
     */
    private fun scheduleFirstFrameCheck(ticket: Int) {
        handler.postDelayed({
            if (ticket != generation || errorReported) return@postDelayed
            val exo = player ?: return@postDelayed
            if (firstFrameRendered || !tracksKnown || !hasSupportedVideoTrack) {
                return@postDelayed
            }
            if (!exo.playWhenReady) return@postDelayed
            // 續播位本身唔係進度：由 600 秒續播、慢源仲 buffering
            // 嗰陣 currentPosition 一開始就 >1000，唔可以當有進展
            // 誤殺。要 READY 或者位置真係越過起播位先算。
            val progressing = exo.playbackState == Player.STATE_READY ||
                exo.currentPosition > openStartMs + 1000
            if (!progressing) return@postDelayed
            exo.pause()
            reportError("exoplayer_error no_first_frame")
            emitState()
        }, FIRST_FRAME_TIMEOUT_MS)
    }

    private fun stopPlayback() {
        generation++
        errorReported = false
        val exo = player ?: return
        exo.stop()
        exo.clearMediaItems()
        updateKeepScreenOn()
        emitState()
    }

    private fun reportError(message: String) {
        if (errorReported) return
        errorReported = true
        eventSink?.success(mapOf("type" to "error", "message" to message))
    }

    private fun emitState() {
        val sink = eventSink ?: return
        val exo = player
        if (exo == null) {
            sink.success(
                mapOf(
                    "type" to "state",
                    "positionMs" to 0L,
                    "durationMs" to 0L,
                    "bufferMs" to 0L,
                    "playing" to false,
                    "buffering" to false,
                    "completed" to false,
                    "volume" to 100.0,
                    "rate" to 1.0,
                    "videoWidth" to 0,
                    "videoHeight" to 0,
                    "audioOnly" to false
                )
            )
            return
        }
        val size = exo.videoSize
        var width = (size.width * size.pixelWidthHeightRatio).roundToInt()
        var height = size.height
        if (size.unappliedRotationDegrees == 90 ||
            size.unappliedRotationDegrees == 270
        ) {
            val swap = width
            width = height
            height = swap
        }
        sink.success(
            mapOf(
                "type" to "state",
                "positionMs" to exo.currentPosition.coerceAtLeast(0L),
                "durationMs" to if (exo.duration == C.TIME_UNSET) {
                    0L
                } else {
                    exo.duration.coerceAtLeast(0L)
                },
                "bufferMs" to exo.bufferedPosition.coerceAtLeast(0L),
                "playing" to exo.isPlaying,
                "buffering" to (exo.playbackState == Player.STATE_BUFFERING),
                "completed" to (exo.playbackState == Player.STATE_ENDED),
                "volume" to (exo.volume * 100).toDouble(),
                "rate" to exo.playbackParameters.speed.toDouble(),
                "videoWidth" to width,
                "videoHeight" to height,
                // 純音頻判定睇軌道，唔睇 videoSize==0（未出首幀都係 0）。
                "audioOnly" to (tracksKnown && !hasVideoTrack)
            )
        )
    }

    private fun errorCategory(error: PlaybackException): String =
        when (error.errorCode) {
            PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED,
            PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT ->
                "io_network"
            PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS,
            PlaybackException.ERROR_CODE_IO_INVALID_HTTP_CONTENT_TYPE ->
                "io_http"
            PlaybackException.ERROR_CODE_IO_FILE_NOT_FOUND,
            PlaybackException.ERROR_CODE_IO_NO_PERMISSION,
            PlaybackException.ERROR_CODE_IO_CLEARTEXT_NOT_PERMITTED,
            PlaybackException.ERROR_CODE_IO_READ_POSITION_OUT_OF_RANGE,
            PlaybackException.ERROR_CODE_IO_UNSPECIFIED -> "io"
            PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED,
            PlaybackException.ERROR_CODE_PARSING_MANIFEST_MALFORMED,
            PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED,
            PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED ->
                "parsing"
            PlaybackException.ERROR_CODE_DECODER_INIT_FAILED,
            PlaybackException.ERROR_CODE_DECODER_QUERY_FAILED,
            PlaybackException.ERROR_CODE_DECODING_FAILED,
            PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES,
            PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED ->
                "decoder"
            PlaybackException.ERROR_CODE_TIMEOUT -> "timeout"
            else -> "unknown"
        }

    private companion object {
        const val STATE_INTERVAL_MS = 500L
        const val FIRST_FRAME_TIMEOUT_MS = 12_000L
    }
}
