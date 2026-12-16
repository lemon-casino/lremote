package cn.song.zremote

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {

    companion object {
        private const val REQ_PICK_QR_IMAGE = 4102
        private const val MAX_PICK_IMAGE_BYTES = 25 * 1024 * 1024L
    }

    private var deeplinkChannel: MethodChannel? = null
    private var pendingLink: String? = null
    private var pendingPickImageResult: MethodChannel.Result? = null
    private val ioExecutor = Executors.newSingleThreadExecutor()

    override fun onDestroy() {
        pendingPickImageResult?.success(null)
        pendingPickImageResult = null
        ioExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val data = intent.dataString ?: return
        if (deeplinkChannel != null) {
            deeplinkChannel?.invokeMethod("onLink", data)
        } else {
            pendingLink = data
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_PICK_QR_IMAGE) return
        val callback = pendingPickImageResult ?: return
        pendingPickImageResult = null
        val pickedUri = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (pickedUri == null) {
            callback.success(null)
            return
        }
        val appContext = applicationContext
        val targetFile = File(cacheDir, "qr_album_pick.img")
        ioExecutor.execute {
            val resolvedPath = try {
                appContext.contentResolver.openInputStream(pickedUri)?.use { input ->
                    targetFile.outputStream().use { output ->
                        val buffer = ByteArray(16 * 1024)
                        var total = 0L
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            total += read
                            if (total > MAX_PICK_IMAGE_BYTES) {
                                throw IllegalArgumentException("image too large")
                            }
                            output.write(buffer, 0, read)
                        }
                    }
                    targetFile.absolutePath
                }
            } catch (_: Exception) {
                null
            }
            runOnUiThread {
                callback.success(resolvedPath)
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        deeplinkChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "zremote/deeplink",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "initial" -> {
                        val data = pendingLink ?: intent?.dataString
                        pendingLink = null
                        result.success(data)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "zremote/keepalive",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    try {
                        KeepAliveService.start(this)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("start_failed", e.message, null)
                    }
                }
                "stop" -> {
                    stopService(Intent(this, KeepAliveService::class.java))
                    result.success(null)
                }
                "updateNotification" -> {
                    val args = call.arguments as? Map<*, *>
                    val title = (args?.get("title") as? String)?.trim().orEmpty()
                    val body = (args?.get("body") as? String)?.trim().orEmpty()
                    KeepAliveService.updateStatus(this, title, body)
                    result.success(null)
                }
                "notifyAlert" -> {
                    val args = call.arguments as? Map<*, *>
                    val alertId = (args?.get("id") as? Number)?.toInt() ?: 902
                    val title = (args?.get("title") as? String)?.trim().orEmpty()
                    val body = (args?.get("body") as? String)?.trim().orEmpty()
                    if (title.isNotEmpty()) {
                        KeepAliveService.postAlert(this, alertId, title, body)
                    }
                    result.success(null)
                }
                "isRunning" -> result.success(KeepAliveService.isRunning)
                "isBlocked" -> result.success(KeepAliveService.lastStartBlocked)
                "isBatteryIgnored" -> result.success(isBatteryIgnored())
                "requestBatteryIgnore" -> {
                    if (requestBatteryIgnore()) result.success(null)
                    else result.error("battery_ignore_failed", null, null)
                }
                "requestVendorExemption" -> {
                    if (requestVendorExemption()) result.success(null)
                    else result.error("vendor_exemption_failed", null, null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "zremote/app",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "openAppSettings" -> {
                    try {
                        startActivity(
                            Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("open_failed", e.message, null)
                    }
                }
                "pickImage" -> {
                    if (pendingPickImageResult != null) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    try {
                        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
                            type = "image/*"
                            addCategory(Intent.CATEGORY_OPENABLE)
                        }
                        pendingPickImageResult = result
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQ_PICK_QR_IMAGE)
                    } catch (_: Exception) {
                        pendingPickImageResult = null
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun isBatteryIgnored(): Boolean =
        (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .isIgnoringBatteryOptimizations(packageName)

    private fun requestBatteryIgnore(): Boolean = try {
        startActivity(
            Intent(
                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:$packageName"),
            ),
        )
        true
    } catch (e: Exception) {
        false
    }

    private fun requestVendorExemption(): Boolean {
        val miuiCandidates = listOf(
            Intent().setClassName(
                "com.miui.powerkeeper",
                "com.miui.powerkeeper.powersettings.PowerSettingsActivity",
            ),
            Intent().setClassName(
                "com.miui.powerkeeper",
                "com.miui.powerkeeper.ui.HiddenAppsConfigActivity",
            )
                .putExtra("package_name", packageName)
                .putExtra("power_keeper_activity", "PowerKeeperActivityCustom"),
            Intent().setClassName(
                "com.miui.securitycenter",
                "com.miui.permcenter.autostart.AutoStartManagementActivity",
            ),
        )
        for (intent in miuiCandidates) {
            try {
                startActivity(intent)
                return true
            } catch (e: Exception) {
            }
        }
        return try {
            startActivity(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:$packageName"),
                ),
            )
            true
        } catch (e: Exception) {
            false
        }
    }
}
