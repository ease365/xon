package dev.xon.xon

import android.app.ActivityOptions
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat
import androidx.core.app.Person
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone

class AssistantStandbyService : Service() {
    companion object {
        const val START = "dev.xon.xon.assistant.START"
        const val STOP = "dev.xon.xon.assistant.STOP"
        const val DECLINE = "dev.xon.xon.assistant.DECLINE"
        const val CALL_ID = "callId"
        private const val STANDBY_CHANNEL = "xon_assistant_standby"
        private const val CALL_CHANNEL = "xon_assistant_calls"
        private const val STANDBY_NOTIFICATION = 72
        private const val CALL_NOTIFICATION = 73
        var running = false
            private set
        var online = false
            private set
        var offeredCall: String? = null
            private set
        var pendingAnswer: String? = null
        var offeredKind: String? = null
            private set
        private var ringUntil = 0L

        fun currentCall(id: String): Boolean = offeredCall == id && System.currentTimeMillis() < ringUntil
        fun silenceIncoming(manager: NotificationManager) = manager.cancel(CALL_NOTIFICATION)
        fun callNotifications(manager: NotificationManager): Boolean =
            Build.VERSION.SDK_INT < 26 ||
                manager.getNotificationChannel(CALL_CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
    }

    private val handler = Handler(Looper.getMainLooper())
    private val manager by lazy { getSystemService(NotificationManager::class.java) }
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null
    private val displayed = LinkedHashMap<String, Long>()
    private val dateFormat = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
        timeZone = TimeZone.getTimeZone("UTC")
    }
    private var generation = 0
    private val stopRinging = Runnable { clearCall() }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            STOP -> {
                pendingAnswer = null
                stopSelf()
            }
            DECLINE -> {
                val id = intent.getStringExtra(CALL_ID)
                if (id != null && currentCall(id)) {
                    clearCall()
                    channel?.invokeMethod("decline", id)
                }
                if (!running) stopSelf()
            }
            START -> {
                val identity = listOf("url", "fingerprint", "token", "deviceId")
                    .associateWith { intent.getStringExtra(it).orEmpty() }
                if (identity.values.any { it.isBlank() }) {
                    stopSelf()
                    return START_NOT_STICKY
                }
                try {
                    start(identity)
                } catch (_: Exception) {
                    stopSelf()
                }
            }
            else -> stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun start(identity: Map<String, String>) {
        createChannels()
        online = false
        val notification = standbyNotification()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(STANDBY_NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } else {
            startForeground(STANDBY_NOTIFICATION, notification)
        }
        generation++
        val current = generation
        clearCall()
        channel?.setMethodCallHandler(null)
        engine?.destroy()
        running = true
        online = false
        val next = FlutterEngine(this, null, false)
        engine = next
        channel = MethodChannel(next.dartExecutor.binaryMessenger, "xon/assistant-background").also { bridge ->
            bridge.setMethodCallHandler { call, result ->
                if (generation != current) {
                    result.success(null)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "identity" -> result.success(identity)
                    "offers" -> {
                        online = call.argument<Boolean>("online") == true
                        manager.notify(STANDBY_NOTIFICATION, standbyNotification())
                        updateCalls(call.argument<List<Map<String, Any>>>("calls").orEmpty())
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        val loader = FlutterInjector.instance().flutterLoader()
        next.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(
            loader.findAppBundlePath(), "package:xon/features/assistant/assistant_standby.dart", "runAssistantStandby"
        ))
    }

    private fun createChannels() {
        if (Build.VERSION.SDK_INT < 26) return
        manager.createNotificationChannel(NotificationChannel(STANDBY_CHANNEL, "接听待命", NotificationManager.IMPORTANCE_LOW))
        manager.createNotificationChannel(NotificationChannel(CALL_CHANNEL, "Xon 小助手来电", NotificationManager.IMPORTANCE_HIGH).apply {
            description = "小助手需要你回答，或有重要任务结果"
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            enableVibration(true)
            setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE).build())
        })
    }

    private fun standbyNotification(): Notification {
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getService(this, 0, Intent(this, AssistantStandbyService::class.java).setAction(STOP), PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Builder(this, STANDBY_CHANNEL)
            .setContentTitle("Xon 小助手 · 接听待命")
            .setContentText(if (online) "已连接电脑" else "电脑暂不可达")
            .setSmallIcon(android.R.drawable.stat_sys_phone_call)
            .setOngoing(true)
            .setContentIntent(open)
            .addAction(0, "关闭待命", stop)
            .build()
    }

    private fun updateCalls(calls: List<Map<String, Any>>) {
        if (!online) {
            clearCall()
            return
        }
        val ids = calls.mapNotNull { it["id"] as? String }.toSet()
        if (offeredCall in ids) return
        clearCall()
        displayed.entries.removeAll { it.value <= System.currentTimeMillis() }
        for (call in calls) {
            val id = call["id"] as? String ?: continue
            val end = runCatching { dateFormat.parse(call["ringUntil"] as String)?.time }.getOrNull() ?: continue
            if (end <= System.currentTimeMillis() || displayed.containsKey(id)) continue
            if (!manager.areNotificationsEnabled() || !callNotifications(manager)) return
            displayed[id] = end
            showCall(id, call["kind"] as? String, end)
            break
        }
    }

    private fun showCall(id: String, kind: String?, end: Long) {
        offeredCall = id
        offeredKind = kind
        ringUntil = end
        val declineIntent = Intent(this, AssistantStandbyService::class.java).setAction(DECLINE)
            .setData(Uri.parse("xon-call://decline/$id")).putExtra(CALL_ID, id)
        val decline = PendingIntent.getService(this, 0, declineIntent, PendingIntent.FLAG_IMMUTABLE)
        val answer = incomingIntent(id, "answer")
        val screen = incomingIntent(id, "show")
        val publicVersion = NotificationCompat.Builder(this, CALL_CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_phone_call)
            .setContentTitle("Xon 小助手来电").build()
        val reason = when (kind) {
            "question" -> "任务需要你回答"
            "approval" -> "任务需要你确认操作"
            else -> "有任务结果需要告诉你"
        }
        val builder = NotificationCompat.Builder(this, CALL_CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_phone_call)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setDefaults(NotificationCompat.DEFAULT_VIBRATE)
            .setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE), AudioManager.STREAM_RING)
            .setStyle(NotificationCompat.CallStyle.forIncomingCall(Person.Builder().setName("Xon 小助手").setImportant(true).build(), decline, answer))
            .setContentText(reason)
            .setContentIntent(screen)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion)
            .setTimeoutAfter((end - System.currentTimeMillis()).coerceAtLeast(1))
        if (Build.VERSION.SDK_INT < 34 || manager.canUseFullScreenIntent()) builder.setFullScreenIntent(screen, true)
        val notification = builder.build().apply { flags = flags or Notification.FLAG_INSISTENT }
        manager.notify(CALL_NOTIFICATION, notification)
        handler.postDelayed(stopRinging, (end - System.currentTimeMillis()).coerceAtLeast(1))
    }

    private fun incomingIntent(id: String, action: String): PendingIntent {
        val intent = Intent(this, AssistantIncomingActivity::class.java)
            .setAction(action).setData(Uri.parse("xon-call://$action/$id")).putExtra(CALL_ID, id)
        val options = if (Build.VERSION.SDK_INT >= 35) ActivityOptions.makeBasic().apply {
            setPendingIntentCreatorBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED)
        }.toBundle() else null
        return PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE, options)
    }

    private fun clearCall() {
        handler.removeCallbacks(stopRinging)
        offeredCall = null
        offeredKind = null
        ringUntil = 0
        manager.cancel(CALL_NOTIFICATION)
    }

    override fun onDestroy() {
        generation++
        clearCall()
        running = false
        online = false
        pendingAnswer = null
        channel?.setMethodCallHandler(null)
        engine?.destroy()
        engine = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}
