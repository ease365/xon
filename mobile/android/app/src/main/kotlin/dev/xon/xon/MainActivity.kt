package dev.xon.xon

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.view.WindowManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.PowerManager
import android.content.Intent

class MainActivity : FlutterActivity() {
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
        if (!attachmentPicker.permissionResult(requestCode, grantResults)) super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xon/device").setMethodCallHandler { call, result ->
            if (call.method == "pickAttachment") {
                attachmentPicker.pick(call.arguments as? String ?: "", result)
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
