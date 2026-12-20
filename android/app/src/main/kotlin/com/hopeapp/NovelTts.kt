package com.hopeapp

// 仓鼠小说听书原生层：TextToSpeech + 前台服务（mediaPlayback）+ 通知栏控制。
//
// 注册方式（MainActivity.configureFlutterEngine 里加一行）：
//   NovelTts.register(this, flutterEngine.dartExecutor.binaryMessenger)
//
// 通道与 Dart 侧 lib/novel/novel_tts.dart 对应：
//   MethodChannel  cangshu/novel_tts        speak/pause/resume/stop/setRate/setPitch
//   EventChannel   cangshu/novel_tts_events done/error/progress/stopped/action
//
// 注意：本地包名 com.guoapp；同步到仓库（com.hopeapp）时只需改上面 package 一行，
// 广播 action 用的是 com.cangshu.* 前缀，与包名无关，不用改。

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

object NovelTts {
    private const val METHOD_CHANNEL = "cangshu/novel_tts"
    private const val EVENT_CHANNEL = "cangshu/novel_tts_events"
    const val ACTION_PAUSE = "com.cangshu.NOVEL_TTS_PAUSE"
    const val ACTION_RESUME = "com.cangshu.NOVEL_TTS_RESUME"
    const val ACTION_STOP = "com.cangshu.NOVEL_TTS_STOP"
    const val EXTRA_TITLE = "title"
    const val EXTRA_PAUSED = "paused"

    private val mainHandler = Handler(Looper.getMainLooper())
    private var appContext: Context? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var eventSink: EventChannel.EventSink? = null
    private var receiver: BroadcastReceiver? = null

    private var rate = 1.0f
    private var pitch = 1.0f
    private var title = ""
    private var paused = false

    // TTS 引擎异步初始化，初始化完成前收到的 speak 先排队。
    private data class PendingSpeak(val text: String, val index: Int)
    private var pending: PendingSpeak? = null

    fun register(context: Context, messenger: BinaryMessenger) {
        appContext = context.applicationContext
        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "speak" -> {
                    val text = call.argument<String>("text") ?: ""
                    rate = (call.argument<Double>("rate") ?: 1.0).toFloat()
                    pitch = (call.argument<Double>("pitch") ?: 1.0).toFloat()
                    title = call.argument<String>("title") ?: title
                    val index = call.argument<Int>("index") ?: 0
                    paused = false
                    speak(text, index)
                    result.success(null)
                }
                "pause" -> {
                    // 原生 TextToSpeech 没有 pause：停掉当前句，
                    // Dart 侧 resume 时重读当前句（从句首开始）。
                    paused = true
                    tts?.stop()
                    refreshService()
                    result.success(null)
                }
                "resume" -> {
                    // 真正的重读由 Dart 侧发 speak 完成，这里只同步状态。
                    paused = false
                    refreshService()
                    result.success(null)
                }
                "stop" -> {
                    paused = false
                    pending = null
                    tts?.stop()
                    stopService()
                    result.success(null)
                }
                "setRate" -> {
                    rate = (call.argument<Double>("rate") ?: 1.0).toFloat()
                    tts?.setSpeechRate(rate)
                    result.success(null)
                }
                "setPitch" -> {
                    pitch = (call.argument<Double>("pitch") ?: 1.0).toFloat()
                    tts?.setPitch(pitch)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            }
        )
        registerReceiver(context.applicationContext)
        ensureTts(context.applicationContext)
    }

    private fun ensureTts(context: Context) {
        if (tts != null) return
        tts = TextToSpeech(context) { status ->
            if (status == TextToSpeech.SUCCESS) {
                val engine = tts
                val result = engine?.setLanguage(Locale.SIMPLIFIED_CHINESE)
                if (result == TextToSpeech.LANG_MISSING_DATA ||
                    result == TextToSpeech.LANG_NOT_SUPPORTED
                ) {
                    // 设备没装中文语音包时退回系统默认语言，至少能出声。
                    engine?.setLanguage(Locale.getDefault())
                }
                engine?.setOnUtteranceProgressListener(progressListener)
                ttsReady = true
                pending?.let {
                    pending = null
                    speakNow(it.text, it.index)
                }
            } else {
                ttsReady = false
                emit(mapOf("type" to "error", "index" to (pending?.index ?: 0),
                    "message" to "听书服务未就绪"))
                pending = null
            }
        }
    }

    private val progressListener = object : UtteranceProgressListener() {
        override fun onStart(utteranceId: String?) {}

        override fun onDone(utteranceId: String?) {
            emit(mapOf("type" to "done", "index" to indexOf(utteranceId)))
        }

        @Deprecated("Deprecated in Java")
        override fun onError(utteranceId: String?) {
            emit(mapOf("type" to "error", "index" to indexOf(utteranceId),
                "message" to "朗读出错"))
        }

        override fun onError(utteranceId: String?, errorCode: Int) {
            emit(mapOf("type" to "error", "index" to indexOf(utteranceId),
                "message" to "朗读出错（$errorCode）"))
        }

        override fun onStop(utteranceId: String?, interrupted: Boolean) {
            // pause/stop 打断的回执，Dart 侧不要当成 done 推进下一句。
            emit(mapOf("type" to "stopped", "index" to indexOf(utteranceId)))
        }

        override fun onRangeStart(utteranceId: String?, start: Int, end: Int, frame: Int) {
            emit(mapOf("type" to "progress", "index" to indexOf(utteranceId),
                "start" to start, "end" to end))
        }
    }

    private fun indexOf(utteranceId: String?): Int =
        utteranceId?.toIntOrNull() ?: 0

    private fun speak(text: String, index: Int) {
        val context = appContext ?: return
        ensureTts(context)
        if (!ttsReady) {
            pending = PendingSpeak(text, index)
            startService()
            return
        }
        speakNow(text, index)
    }

    private fun speakNow(text: String, index: Int) {
        val engine = tts ?: return
        engine.setSpeechRate(rate)
        engine.setPitch(pitch)
        val params = Bundle()
        val result = engine.speak(text, TextToSpeech.QUEUE_FLUSH, params, index.toString())
        if (result == TextToSpeech.ERROR) {
            emit(mapOf("type" to "error", "index" to index,
                "message" to "听书服务未就绪"))
            return
        }
        startService()
    }

    private fun emit(event: Map<String, Any>) {
        mainHandler.post { eventSink?.success(event) }
    }

    // ---- 通知栏按钮：广播回来再转成事件发给 Dart ----

    private fun registerReceiver(context: Context) {
        if (receiver != null) return
        val broadcastReceiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                when (intent?.action) {
                    ACTION_PAUSE -> {
                        paused = true
                        tts?.stop()
                        refreshService()
                        emit(mapOf("type" to "action", "action" to "pause"))
                    }
                    ACTION_RESUME -> {
                        paused = false
                        refreshService()
                        // Dart 收到后重读当前句。
                        emit(mapOf("type" to "action", "action" to "resume"))
                    }
                    ACTION_STOP -> {
                        paused = false
                        pending = null
                        tts?.stop()
                        stopService()
                        emit(mapOf("type" to "action", "action" to "stop"))
                    }
                }
            }
        }
        val filter = IntentFilter().apply {
            addAction(ACTION_PAUSE)
            addAction(ACTION_RESUME)
            addAction(ACTION_STOP)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(broadcastReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(broadcastReceiver, filter)
        }
        receiver = broadcastReceiver
    }

    // ---- 前台服务 ----

    private fun serviceIntent(): Intent? {
        val context = appContext ?: return null
        return Intent(context, NovelTtsService::class.java).apply {
            putExtra(EXTRA_TITLE, title)
            putExtra(EXTRA_PAUSED, paused)
        }
    }

    private fun startService() {
        val context = appContext ?: return
        val intent = serviceIntent() ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            context.startForegroundService(intent)
        } else {
            context.startService(intent)
        }
    }

    /** 暂停/继续时刷新通知（按钮文案与播放状态）。 */
    private fun refreshService() = startService()

    private fun stopService() {
        val context = appContext ?: return
        context.stopService(Intent(context, NovelTtsService::class.java))
    }
}

/**
 * 听书前台服务：mediaPlayback 类型，通知栏显示书名 + 暂停/继续/停止，
 * 带基础 MediaSession（锁屏/耳机按键的播放暂停停止走同一套广播）。
 */
class NovelTtsService : Service() {
    private var mediaSession: MediaSession? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
        mediaSession = MediaSession(this, "cangshu_novel_tts").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPause() = sendAction(NovelTts.ACTION_PAUSE)
                override fun onPlay() = sendAction(NovelTts.ACTION_RESUME)
                override fun onStop() = sendAction(NovelTts.ACTION_STOP)
            })
            isActive = true
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(NovelTts.EXTRA_TITLE) ?: ""
        val paused = intent?.getBooleanExtra(NovelTts.EXTRA_PAUSED, false) ?: false
        updateSession(title, paused)
        val notification = buildNotification(title, paused)
        val started = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        }.isSuccess
        if (!started) stopSelf(startId)
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        mediaSession?.isActive = false
        mediaSession?.release()
        mediaSession = null
        super.onDestroy()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        sendAction(NovelTts.ACTION_STOP)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    private fun sendAction(action: String) {
        // 显式包名广播，只发给自己注册的接收器。
        sendBroadcast(Intent(action).setPackage(packageName))
    }

    private fun updateSession(title: String, paused: Boolean) {
        val session = mediaSession ?: return
        session.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, "仓鼠听书")
                .build()
        )
        val state = if (paused) PlaybackState.STATE_PAUSED else PlaybackState.STATE_PLAYING
        session.setPlaybackState(
            PlaybackState.Builder()
                .setActions(
                    PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                        PlaybackState.ACTION_STOP
                )
                .setState(state, 0L, 1.0f)
                .build()
        )
    }

    private fun actionIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(action).setPackage(packageName)
        return PendingIntent.getBroadcast(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun buildNotification(title: String, paused: Boolean): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val toggleAction = if (paused) NovelTts.ACTION_RESUME else NovelTts.ACTION_PAUSE
        val toggleIcon = if (paused) {
            android.R.drawable.ic_media_play
        } else {
            android.R.drawable.ic_media_pause
        }
        val toggleLabel = if (paused) "继续" else "暂停"
        builder
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(if (title.isEmpty()) "仓鼠听书" else title)
            .setContentText(if (paused) "已暂停" else "正在朗读")
            .setOngoing(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(toggleIcon, toggleLabel, actionIntent(toggleAction, 1))
            .addAction(
                android.R.drawable.ic_menu_close_clear_cancel,
                "停止",
                actionIntent(NovelTts.ACTION_STOP, 2)
            )
        mediaSession?.let { session ->
            builder.setStyle(
                Notification.MediaStyle()
                    .setMediaSession(session.sessionToken)
                    .setShowActionsInCompactView(0, 1)
            )
        }
        return builder.build()
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "仓鼠听书", NotificationManager.IMPORTANCE_LOW)
                .apply { description = "小说听书播放控制" }
        )
    }

    companion object {
        private const val CHANNEL_ID = "cangshu_novel_tts"
        private const val NOTIFICATION_ID = 4711
    }
}
