package dev.xon.xon

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel
import android.view.WindowManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.PowerManager
import android.content.Intent
import android.Manifest
import android.app.NotificationManager
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.core.content.ContextCompat

class MainActivity : FlutterActivity() {
    private var standbyPermission: Pair<Intent, MethodChannel.Result>? = null
    private var standbyChannel: MethodChannel? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val notificationRequest = 6123

    private val attachmentPicker by lazy { AttachmentPicker(this) }

    @Suppress("DEPRECATION")
    private fun installedAppVersion(): String? {
        val info = packageManager.getPackageInfo(packageName, 0)
        val name = info.versionName?.takeIf { it.isNotBlank() } ?: return null
        val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            info.versionCode.toLong()
        }
        return "$name+$code"
    }
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!attachmentPicker.activityResult(requestCode, resultCode, data)) super.onActivityResult(requestCode, resultCode, data)
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (requestCode == notificationRequest) {
            val pending = standbyPermission
            standbyPermission = null
            if (pending != null) {
                pending.second.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED && startStandby(pending.first))
            }
            return
        }
        if (!attachmentPicker.permissionResult(requestCode, grantResults)) super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
    private fun startStandby(intent: Intent): Boolean = try {
        if (!getSystemService(NotificationManager::class.java).areNotificationsEnabled() || isFinishing) false
        else {
            ContextCompat.startForegroundService(this, intent)
            true
        }
    } catch (_: Exception) { false }

    private fun configureStandby(engine: FlutterEngine) {
        val manager = getSystemService(NotificationManager::class.java)
        standbyChannel = MethodChannel(engine.dartExecutor.binaryMessenger, "xon/assistant-standby").also { bridge ->
            bridge.setMethodCallHandler { call, result ->
                when (call.method) {
                    "state" -> result.success(mapOf(
                        "running" to AssistantStandbyService.running,
                        "online" to AssistantStandbyService.online,
                        "incoming" to (AssistantStandbyService.offeredCall != null),
                        "notifications" to (manager.areNotificationsEnabled() && AssistantStandbyService.callNotifications(manager)),
                        "fullScreen" to (Build.VERSION.SDK_INT < 34 || manager.canUseFullScreenIntent()),
                    ))
                    "start" -> {
                        val intent = Intent(this, AssistantStandbyService::class.java).setAction(AssistantStandbyService.START)
                        for (key in listOf("url", "fingerprint", "token", "deviceId")) {
                            intent.putExtra(key, call.argument<String>(key))
                        }
                        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                            if (standbyPermission != null) result.success(false)
                            else {
                                standbyPermission = intent to result
                                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), notificationRequest)
                            }
                        } else result.success(startStandby(intent))
                    }
                    "stop" -> {
                        stopService(Intent(this, AssistantStandbyService::class.java))
                        AssistantStandbyService.pendingAnswer = null
                        result.success(null)
                    }
                    "takeCall" -> {
                        val id = AssistantStandbyService.pendingAnswer
                        AssistantStandbyService.pendingAnswer = null
                        result.success(id)
                    }
                    "settings" -> {
                        val action = if (Build.VERSION.SDK_INT >= 34 && !manager.canUseFullScreenIntent())
                            Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT else Settings.ACTION_APPLICATION_DETAILS_SETTINGS
                        startActivity(Intent(action, Uri.parse("package:$packageName")))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        if (AssistantStandbyService.pendingAnswer != null) standbyChannel?.invokeMethod("answerReady", null)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (AssistantStandbyService.pendingAnswer != null) standbyChannel?.invokeMethod("answerReady", null)
    }

    override fun onDestroy() {
        standbyPermission?.second?.success(false)
        standbyPermission = null
        standbyChannel?.setMethodCallHandler(null)
        stopNetworkWatch()
        super.onDestroy()
    }

    private fun stopNetworkWatch() {
        val callback = networkCallback ?: return
        networkCallback = null
        val manager = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
        manager.unregisterNetworkCallback(callback)
    }

    private fun configureNetworkWatch(engine: FlutterEngine) {
        EventChannel(engine.dartExecutor.binaryMessenger, "xon/default-network")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    stopNetworkWatch()
                    val manager = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
                    var current = manager.activeNetwork
                    val callback = object : ConnectivityManager.NetworkCallback() {
                        private fun update() = runOnUiThread {
                            if (networkCallback !== this) return@runOnUiThread
                            val next = manager.activeNetwork
                            if (next == current) return@runOnUiThread
                            current = next
                            events.success(null)
                        }
                        override fun onAvailable(network: Network) = update()
                        override fun onLost(network: Network) = update()
                    }
                    try {
                        manager.registerDefaultNetworkCallback(callback)
                        networkCallback = callback
                    } catch (_: RuntimeException) {
                        events.error("network_watch_unavailable", null, null)
                    }
                }
                override fun onCancel(arguments: Any?) = stopNetworkWatch()
            })
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        configureStandby(flutterEngine)
        configureNetworkWatch(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xon/device").setMethodCallHandler { call, result ->
            if (call.method == "pickAttachment") {
                attachmentPicker.pick(call.arguments as? String ?: "", result)
            } else if (call.method == "pruneAttachments") {
                attachmentPicker.prune(call.arguments as? List<*>, result)
            } else if (call.method == "appVersion") {
                try {
                    result.success(installedAppVersion())
                } catch (_: Exception) {
                    result.error("version_unavailable", "App version unavailable", null)
                }
            } else if (call.method == "setKeepScreenOn") {
                if (call.arguments == true) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
                result.success(null)
            } else if (call.method == "networkSnapshot") {
                try {
                    val manager = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
                    val active = manager.activeNetwork
                    val caps = manager.getNetworkCapabilities(active)
                    val wifi = manager.allNetworks.mapNotNull { manager.getNetworkCapabilities(it) }
                        .filter { it.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) }
                    val transport = when {
                        caps == null -> "none"
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                        else -> "other"
                    }
                    result.success(mapOf(
                        "transport" to transport,
                        "networkId" to active?.toString()?.toIntOrNull(),
                        "validated" to (caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true),
                        "metered" to manager.isActiveNetworkMetered,
                        "wifiAvailable" to wifi.isNotEmpty(),
                        "wifiValidated" to wifi.any { it.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) },
                        "powerSave" to (getSystemService(POWER_SERVICE) as PowerManager).isPowerSaveMode
                    ))
                } catch (_: Exception) {
                    result.error("network_unavailable", "Network snapshot unavailable", null)
                }
            } else {
                result.notImplemented()
            }
        }
    }
}
