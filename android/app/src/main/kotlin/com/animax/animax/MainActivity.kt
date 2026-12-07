package com.animax.animax

import android.Manifest
import android.app.PictureInPictureParams
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.content.ClipData
import android.content.Intent
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import android.content.res.Configuration
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.util.Rational
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingStorageResult: MethodChannel.Result? = null
    private var pendingNearbyResult: MethodChannel.Result? = null
    private var pendingImageResult: MethodChannel.Result? = null
    private var pendingPlayerResult: MethodChannel.Result? = null
    private var nearby: NearbyHelper? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val main = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val nearbyChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "animax/nearby")
        nearbyChannel.setMethodCallHandler { call, result ->
            try {
                val nb = nearby ?: NearbyHelper(applicationContext, nearbyChannel).also { nearby = it }
                when (call.method) {
                    "permissions" -> requestNearbyPermissions(result)
                    "send" -> {
                        @Suppress("UNCHECKED_CAST")
                        val meta = (call.argument<Map<String, Any?>>("meta") ?: emptyMap())
                        nb.startSending(
                            call.argument<String>("name") ?: "Animax",
                            call.argument<String>("uri") ?: "",
                            meta, result
                        )
                    }
                    "receive" -> nb.startReceiving(result)
                    "connect" -> nb.connect(
                        call.argument<String>("name") ?: "Animax",
                        call.argument<String>("id") ?: "", result
                    )
                    "accept" -> nb.accept(call.argument<String>("id") ?: "", result)
                    "reject" -> { nb.reject(call.argument<String>("id") ?: ""); result.success(true) }
                    "stop" -> { nb.stop(); result.success(true) }
                    else -> result.notImplemented()
                }
            } catch (e: Throwable) {
                // e.g. Google Play services missing on this device.
                result.error("nearby", "خدمات Google Play غير متوفرة: ${e.message}", null)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "animax/app")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openUrl" -> {
                        val url = call.argument<String>("url")
                        if (url.isNullOrBlank()) {
                            result.error("bad_args", "url is required", null)
                            return@setMethodCallHandler
                        }
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("no_handler", e.message, null)
                        }
                    }
                    "setKeepScreenOn" -> {
                        val keep = call.argument<Boolean>("keep") ?: false
                        runOnUiThread {
                            if (keep) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                            result.success(true)
                        }
                    }
                    "setBrightness" -> {
                        // value: 0.01..1.0 (dimmed player), null = system default
                        val value = call.argument<Double>("value")
                        runOnUiThread {
                            val lp = window.attributes
                            lp.screenBrightness = if (value == null || value <= 0.0) {
                                WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                            } else {
                                value.toFloat().coerceIn(0.01f, 1.0f)
                            }
                            window.attributes = lp
                            result.success(true)
                        }
                    }
                    "getBrightness" -> {
                        val b = window.attributes.screenBrightness
                        result.success(if (b < 0f) null else b.toDouble())
                    }
                    "enterPip" -> {
                        // Picture-in-Picture (Android 8+) for the video players.
                        try {
                            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                                result.success(false)
                                return@setMethodCallHandler
                            }
                            val params = PictureInPictureParams.Builder()
                                .setAspectRatio(Rational(16, 9))
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                                params.setSeamlessResizeEnabled(true)
                            }
                            enterPictureInPictureMode(params.build())
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("pip_error", e.message, null)
                        }
                    }
                    "netSpeedKbps" -> {
                        // Estimated downstream bandwidth of the active network.
                        try {
                            val cm = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
                            val caps = cm.getNetworkCapabilities(cm.activeNetwork)
                            result.success(caps?.linkDownstreamBandwidthKbps ?: -1)
                        } catch (e: Exception) {
                            result.success(-1)
                        }
                    }
                    "networkType" -> {
                        // Wi-Fi / cellular / none — used by the bandwidth-based
                        // auto quality picker (hls_quality.dart).
                        try {
                            val cm = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
                            val caps = cm.getNetworkCapabilities(cm.activeNetwork)
                            val type = when {
                                caps == null -> "none"
                                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                                else -> "other"
                            }
                            result.success(type)
                        } catch (e: Exception) {
                            result.error("net_error", e.message, null)
                        }
                    }
                    // ---- Downloads (see DownloadHelper / download_manager.dart) ----
                    "dlMux" -> {
                        val inputs = call.argument<List<String>>("inputs") ?: emptyList()
                        val output = call.argument<String>("output") ?: ""
                        Thread {
                            val ok = DownloadHelper.mux(inputs, output)
                            main.post { result.success(ok) }
                        }.start()
                    }
                    "dlPublish" -> {
                        val path = call.argument<String>("path") ?: ""
                        val name = call.argument<String>("name") ?: "animax"
                        val mime = call.argument<String>("mime") ?: "application/octet-stream"
                        val folder = call.argument<String>("folder") ?: "Files"
                        Thread {
                            DownloadHelper.publish(applicationContext, path, name, mime, folder) { map, err ->
                                main.post {
                                    if (map != null) result.success(map)
                                    else result.error("publish_failed", err, null)
                                }
                            }
                        }.start()
                    }
                    "dlOpen" -> {
                        val uri = call.argument<String>("uri") ?: ""
                        val mime = call.argument<String>("mime") ?: ""
                        result.success(DownloadHelper.open(this, uri, mime))
                    }
                    "dlShareFile" -> {
                        result.success(DownloadHelper.shareFile(
                            this,
                            call.argument<String>("uri") ?: "",
                            call.argument<String>("mime") ?: "",
                            call.argument<String>("text") ?: ""))
                    }
                    "shareText" -> {
                        result.success(DownloadHelper.shareText(
                            this, call.argument<String>("text") ?: ""))
                    }
                    "dlDelete" -> {
                        val uri = call.argument<String>("uri") ?: ""
                        result.success(DownloadHelper.delete(applicationContext, uri))
                    }
                    "dlEnsureStorage" -> {
                        // Only Android 9 and older need a permission to write
                        // into the public Download folder.
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q ||
                            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            result.success(true)
                        } else if (pendingStorageResult != null) {
                            result.success(false)
                        } else {
                            pendingStorageResult = result
                            requestPermissions(
                                arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), 4711
                            )
                        }
                    }
                    "clipCut" -> {
                        val url = call.argument<String>("url") ?: ""
                        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
                        val start = (call.argument<Number>("startMs") ?: 0).toLong()
                        val end = (call.argument<Number>("endMs") ?: 0).toLong()
                        val out = call.argument<String>("output") ?: ""
                        Thread {
                            val ok = DownloadHelper.cutClip(url, headers, start, end, out)
                            main.post { result.success(ok) }
                        }.start()
                    }
                    "dlFetch" -> {
                        val id = call.argument<String>("id") ?: ""
                        val url = call.argument<String>("url") ?: ""
                        val path = call.argument<String>("path") ?: ""
                        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
                        DownloadHelper.startFetch(id, url, headers, path)
                        result.success(true)
                    }
                    "dlFetchStatus" -> {
                        result.success(DownloadHelper.fetchStatus(call.argument<String>("id") ?: ""))
                    }
                    "dlFetchCancel" -> {
                        DownloadHelper.cancelFetch(call.argument<String>("id") ?: "")
                        result.success(true)
                    }
                    "dlFreeSpace" -> {
                        try {
                            val st = android.os.StatFs(
                                Environment.getExternalStorageDirectory().absolutePath
                            )
                            result.success(st.availableBytes)
                        } catch (e: Exception) {
                            result.success(-1L)
                        }
                    }
                    "pickImage" -> {
                        // Gallery / files picker → image bytes (scene search).
                        if (pendingImageResult != null) {
                            result.success(null)
                        } else {
                            pendingImageResult = result
                            try {
                                val i = Intent(Intent.ACTION_GET_CONTENT).apply {
                                    type = "image/*"
                                    addCategory(Intent.CATEGORY_OPENABLE)
                                }
                                @Suppress("DEPRECATION")
                                startActivityForResult(Intent.createChooser(i, "اختر صورة"), 4714)
                            } catch (e: Exception) {
                                pendingImageResult = null
                                result.success(null)
                            }
                        }
                    }
                    // ----- Separate player app («مشغّل أنيماكس») -----
                    "playerStatus" -> result.success(playerStatus())
                    "installPlayer" -> installPlayer(result)
                    "launchPlayer" -> launchPlayer(
                        call.argument<String>("payload") ?: "",
                        call.argument<String>("grantUri") ?: "",
                        result
                    )
                    "getLaunchPayload" -> result.success(launchPayload())
                    "finishWithResult" -> {
                        setResult(RESULT_OK, Intent().putExtra("result", call.argument<String>("result") ?: ""))
                        result.success(true)
                        finish()
                    }
                    "openMainApp" -> {
                        val i = packageManager.getLaunchIntentForPackage(APP_PKG)
                        if (i == null) result.success(false) else {
                            startActivity(i)
                            result.success(true)
                        }
                    }
                    "trafficBytes" -> {
                        // Cumulative bytes this app sent + received since boot
                        // (monthly data budget, data_budget.dart).
                        try {
                            val uid = android.os.Process.myUid()
                            val rx = android.net.TrafficStats.getUidRxBytes(uid)
                            val tx = android.net.TrafficStats.getUidTxBytes(uid)
                            if (rx < 0 || tx < 0) result.success(-1L) else result.success(rx + tx)
                        } catch (e: Exception) {
                            result.success(-1L)
                        }
                    }
                    "audioKeepAlive" -> {
                        val on = call.argument<Boolean>("on") ?: false
                        val i = Intent(this, AudioKeepService::class.java)
                        try {
                            if (on) {
                                i.putExtra("title", call.argument<String>("title") ?: "")
                                if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
                            } else {
                                stopService(i)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "dlKeepAlive" -> {
                        // Partial wake lock so a running download survives the
                        // screen turning off.
                        val on = call.argument<Boolean>("on") ?: false
                        try {
                            if (on) {
                                if (wakeLock == null) {
                                    val pm = getSystemService(POWER_SERVICE) as PowerManager
                                    wakeLock = pm.newWakeLock(
                                        PowerManager.PARTIAL_WAKE_LOCK, "animax:download"
                                    ).apply { setReferenceCounted(false) }
                                }
                                wakeLock?.acquire(3 * 60 * 60 * 1000L)
                            } else {
                                wakeLock?.let { if (it.isHeld) it.release() }
                            }
                        } catch (_: Exception) {}
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    // ------------------------------------------------------------------
    // Separate player app. Animax (com.animax.animax) refuses to run until
    // com.animax.player is installed, signed with the same key and at least
    // as new; every video is played there via an explicit PLAY intent.
    // ------------------------------------------------------------------

    private fun versionOf(pkg: String): Long {
        val pi = packageManager.getPackageInfo(pkg, 0)
        @Suppress("DEPRECATION")
        return if (Build.VERSION.SDK_INT >= 28) pi.longVersionCode else pi.versionCode.toLong()
    }

    private fun sameSigner(other: String): Boolean = try {
        packageManager.checkSignatures(packageName, other) == PackageManager.SIGNATURE_MATCH
    } catch (_: Exception) { false }

    private fun playerStatus(): Map<String, Boolean> {
        val installed = try { packageManager.getPackageInfo(PLAYER_PKG, 0); true } catch (_: Exception) { false }
        val bundled = try { assets.open(BUNDLED_APK).close(); true } catch (_: Exception) { false }
        // Split-per-ABI builds add 1000 × ABI to the version code.
        val upToDate = installed && try { versionOf(PLAYER_PKG) % 1000 >= versionOf(packageName) % 1000 } catch (_: Exception) { false }
        return mapOf(
            "installed" to installed,
            "signatureOk" to (installed && sameSigner(PLAYER_PKG)),
            "upToDate" to upToDate,
            "bundled" to bundled
        )
    }

    /** "installer" (system installer opened), "permission" (user must allow
     *  installs from Animax first), "missing" (not bundled) or "error". */
    private fun installPlayer(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                result.success("permission")
            } catch (_: Exception) { result.success("error") }
            return
        }
        Thread {
            val out = try {
                val f = File(cacheDir, "player/animax_player.apk")
                f.parentFile?.mkdirs()
                assets.open(BUNDLED_APK).use { inp -> f.outputStream().use { inp.copyTo(it) } }
                val uri = FileProvider.getUriForFile(this, "$packageName.files", f)
                val i = Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                main.post { try { startActivity(i) } catch (_: Exception) {} }
                "installer"
            } catch (e: java.io.FileNotFoundException) { "missing" } catch (_: Exception) { "error" }
            main.post { result.success(out) }
        }.start()
    }

    private fun launchPlayer(payload: String, grant: String, result: MethodChannel.Result) {
        if (pendingPlayerResult != null) { result.success(null); return }
        if (!sameSigner(PLAYER_PKG)) { result.error("player", "not genuine", null); return }
        val i = Intent(PLAY_ACTION).setPackage(PLAYER_PKG).putExtra("payload", payload)
        if (grant.isNotEmpty()) {
            try {
                val uri = if (grant.startsWith("content://")) Uri.parse(grant)
                    else FileProvider.getUriForFile(this, "$packageName.files", File(grant))
                i.putExtra("grantedUri", uri.toString())
                i.clipData = ClipData.newRawUri("", uri)
                i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (_: Exception) {}
        }
        pendingPlayerResult = result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(i, 4715)
        } catch (e: Exception) {
            pendingPlayerResult = null
            result.error("player", e.message ?: "launch failed", null)
        }
    }

    /** Player side: the request, only when it really comes from Animax. */
    private fun launchPayload(): Map<String, String>? {
        val it = intent ?: return null
        if (it.action != PLAY_ACTION) return null
        val caller = callingActivity?.packageName ?: return null
        if (caller != APP_PKG || !sameSigner(APP_PKG)) return null
        return mapOf(
            "payload" to (it.getStringExtra("payload") ?: ""),
            "grantedUri" to (it.getStringExtra("grantedUri") ?: "")
        )
    }

    /** Runtime permissions Nearby Connections needs on this Android version. */
    private fun nearbyPermissionList(): Array<String> {
        val l = ArrayList<String>()
        if (Build.VERSION.SDK_INT >= 31) {
            l.add(Manifest.permission.BLUETOOTH_ADVERTISE)
            l.add(Manifest.permission.BLUETOOTH_CONNECT)
            l.add(Manifest.permission.BLUETOOTH_SCAN)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            l.add(Manifest.permission.NEARBY_WIFI_DEVICES)
        } else if (Build.VERSION.SDK_INT >= 29) {
            l.add(Manifest.permission.ACCESS_FINE_LOCATION)
        } else {
            l.add(Manifest.permission.ACCESS_COARSE_LOCATION)
        }
        return l.toTypedArray()
    }

    private fun requestNearbyPermissions(result: MethodChannel.Result) {
        val missing = nearbyPermissionList().filter {
            checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            result.success(true)
            return
        }
        if (pendingNearbyResult != null) {
            result.success(false)
            return
        }
        pendingNearbyResult = result
        requestPermissions(missing.toTypedArray(), 4713)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 4713) {
            val ok = grantResults.isNotEmpty() &&
                grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            pendingNearbyResult?.success(ok)
            pendingNearbyResult = null
            return
        }
        if (requestCode == 4711) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingStorageResult?.success(granted)
            pendingStorageResult = null
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == 4715) {
            val r = pendingPlayerResult ?: return
            pendingPlayerResult = null
            r.success(if (resultCode == RESULT_OK) data?.getStringExtra("result") else null)
            return
        }
        if (requestCode != 4714) return
        val r = pendingImageResult ?: return
        pendingImageResult = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) {
            r.success(null)
            return
        }
        Thread {
            val bytes = try {
                contentResolver.openInputStream(uri)?.use { it.readBytes() }
            } catch (e: Exception) {
                null
            }
            main.post { r.success(bytes) }
        }.start()
    }

    override fun onDestroy() {
        try { nearby?.stop() } catch (_: Throwable) {}
        try { stopService(Intent(this, AudioKeepService::class.java)) } catch (_: Exception) {}
        wakeLock?.let { if (it.isHeld) it.release() }
        super.onDestroy()
    }

    companion object {
        const val APP_PKG = "com.animax.animax"
        const val PLAYER_PKG = "com.animax.player"
        const val PLAY_ACTION = "com.animax.player.PLAY"
        const val BUNDLED_APK = "animax_player.apk"
    }

    override fun onPictureInPictureModeChanged(active: Boolean, config: Configuration) {
        super.onPictureInPictureModeChanged(active, config)
    }
}
