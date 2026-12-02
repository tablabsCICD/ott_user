package com.filmytell.ott

import android.app.UiModeManager
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Bundle
import android.os.StatFs
import android.view.InputDevice
import android.view.MotionEvent
import android.view.OrientationEventListener
import android.view.WindowManager
import com.android.installreferrer.api.InstallReferrerClient
import com.android.installreferrer.api.InstallReferrerStateListener
import com.android.installreferrer.api.ReferrerDetails
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val antiPiracyChannel = "com.filmytell.ott/anti_piracy"
    private val storageChannel = "com.filmytell.ott/storage"
    private val installReferrerChannel = "com.filmytell.ott/install_referrer"
    private val orientationChannel = "com.filmytell.ott/orientation"
    private var uprightListener: OrientationEventListener? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Phones open in portrait (never sideways at launch); rotation is
        // handed back to the system once the phone is held upright. TV and
        // large screens keep their default orientation.
        if (savedInstanceState == null && isPhoneSized()) {
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
            releasePortraitWhenUpright()
        }
        super.onCreate(savedInstanceState)

        // Keep the screen awake during playback-heavy sessions.
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    // TV / Jio STB builds: many TV-box mice and air-mouse remotes report a
    // click as a SOURCE_MOUSE down/up with buttonState == 0. Flutter's
    // Android touch processor treats exactly that as a Chromebook trackpad
    // scroll (PointerPanZoomStart/End, kind=trackpad), so no tap ever reaches
    // the app and no button can be clicked. Give such events the primary
    // button, as a regular mouse reports. Applies to the tv / jio flavors and
    // to any build running on a TV device (e.g. the mobile flavor launched on
    // a TV, which switches to the TV UI at runtime). Phones, tablets and
    // Chromebooks keep Flutter's default (real trackpad scrolling).
    private val isTvBuild by lazy {
        BuildConfig.FLAVOR == "tv" || BuildConfig.FLAVOR == "jio" || isTvDevice()
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        val fixed = withPrimaryButtonForButtonlessMouse(event)
            ?: return super.dispatchTouchEvent(event)
        return try {
            super.dispatchTouchEvent(fixed)
        } finally {
            fixed.recycle()
        }
    }

    /** A copy of [event] with BUTTON_PRIMARY set, or null if unchanged. */
    private fun withPrimaryButtonForButtonlessMouse(event: MotionEvent): MotionEvent? {
        if (!isTvBuild) return null
        if (!event.isFromSource(InputDevice.SOURCE_MOUSE)) return null
        if (event.getToolType(0) != MotionEvent.TOOL_TYPE_MOUSE) return null
        if (event.buttonState != 0) return null
        when (event.actionMasked) {
            // Pressed while down/dragging; ACTION_UP keeps 0 (released).
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE -> Unit
            else -> return null
        }
        val count = event.pointerCount
        val properties = Array(count) { index ->
            MotionEvent.PointerProperties().also { event.getPointerProperties(index, it) }
        }
        val coords = Array(count) { index ->
            MotionEvent.PointerCoords().also { event.getPointerCoords(index, it) }
        }
        return MotionEvent.obtain(
            event.downTime,
            event.eventTime,
            event.action,
            count,
            properties,
            coords,
            event.metaState,
            MotionEvent.BUTTON_PRIMARY,
            event.xPrecision,
            event.yPrecision,
            event.deviceId,
            event.edgeFlags,
            event.source,
            event.flags,
        )
    }

    override fun onDestroy() {
        uprightListener?.disable()
        uprightListener = null
        super.onDestroy()
    }

    /** A phone: not a TV / leanback device and smallest width < 600dp. */
    private fun isPhoneSized(): Boolean {
        // tv / jio flavors (and any TV device) are landscape-only.
        if (isTvBuild) return false
        val uiMode = getSystemService(UI_MODE_SERVICE) as? UiModeManager
        val isTv = uiMode?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        return !isTv && resources.configuration.smallestScreenWidthDp < 600
    }

    /**
     * Keeps the current portrait request until the device is physically
     * upright, then returns rotation to the system (auto-rotate setting).
     * Does nothing if something else (e.g. the full-screen player) changed
     * the requested orientation meanwhile. Non-phones are released at once.
     */
    private fun releasePortraitWhenUpright() {
        uprightListener?.disable()
        uprightListener = null
        if (!isPhoneSized()) {
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            return
        }
        val listener = object : OrientationEventListener(this) {
            override fun onOrientationChanged(degrees: Int) {
                if (degrees == ORIENTATION_UNKNOWN) return
                if (degrees <= 30 || degrees >= 330) {
                    disable()
                    if (uprightListener === this) uprightListener = null
                    if (requestedOrientation == ActivityInfo.SCREEN_ORIENTATION_PORTRAIT) {
                        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
                    }
                }
            }
        }
        if (listener.canDetectOrientation()) {
            uprightListener = listener
            listener.enable()
        } else if (requestedOrientation == ActivityInfo.SCREEN_ORIENTATION_PORTRAIT) {
            // No sensor: nothing to wait for.
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            orientationChannel
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "releasePortraitWhenUpright" -> {
                    releasePortraitWhenUpright()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            installReferrerChannel
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getInstallReferrer" -> fetchInstallReferrer(result)
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            antiPiracyChannel
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "enableSecureScreen" -> {
                    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    result.success(null)
                }
                "disableSecureScreen" -> {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    result.success(null)
                }
                "deviceIntegrity" -> {
                    result.success(
                        mapOf(
                            "rooted" to isRootedDevice(),
                            "jailbroken" to false,
                            "emulator" to isEmulator(),
                            "screenCaptured" to false
                        )
                    )
                }
                "deviceIdentity" -> {
                    result.success(
                        mapOf(
                            "deviceName" to "${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}".trim(),
                            "osVersion" to "Android ${android.os.Build.VERSION.RELEASE}",
                            "isTv" to isTvDevice()
                        )
                    )
                }
                "isTv" -> {
                    result.success(isTvDevice())
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            storageChannel
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "availableBytes" -> {
                    try {
                        val stat = StatFs(filesDir.absolutePath)
                        result.success(stat.availableBytes)
                    } catch (e: Exception) {
                        result.error("STORAGE_ERROR", e.message, null)
                    }
                }
                "totalBytes" -> {
                    try {
                        val stat = StatFs(filesDir.absolutePath)
                        result.success(stat.totalBytes)
                    } catch (e: Exception) {
                        result.error("STORAGE_ERROR", e.message, null)
                    }
                }
                "storageStats" -> {
                    try {
                        val stat = StatFs(filesDir.absolutePath)
                        val available = stat.availableBytes
                        val total = stat.totalBytes
                        val freeRatio = if (total > 0L) (available.toDouble() / total.toDouble()) else 0.0
                        val isLow = freeRatio < 0.20 // Jio guideline: free space below 20%
                        result.success(
                            mapOf(
                                "availableBytes" to available,
                                "totalBytes" to total,
                                "freeRatio" to freeRatio,
                                "freePercent" to (freeRatio * 100.0),
                                "isStorageLow" to isLow
                            )
                        )
                    } catch (e: Exception) {
                        result.error("STORAGE_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun isTvDevice(): Boolean {
        val uiModeManager = getSystemService(android.content.Context.UI_MODE_SERVICE) as? android.app.UiModeManager
        val isTelevisionMode = uiModeManager?.currentModeType == android.content.res.Configuration.UI_MODE_TYPE_TELEVISION
        val hasLeanback = packageManager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_LEANBACK)
        val hasTelevisionFeature = packageManager.hasSystemFeature("android.hardware.type.television")
        return isTelevisionMode || hasLeanback || hasTelevisionFeature
    }

    private fun isRootedDevice(): Boolean {
        val buildTags = android.os.Build.TAGS ?: ""
        if (buildTags.contains("test-keys")) return true

        val rootPaths = arrayOf(
            "/system/app/Superuser.apk",
            "/sbin/su",
            "/system/bin/su",
            "/system/xbin/su",
            "/data/local/xbin/su",
            "/data/local/bin/su",
            "/system/sd/xbin/su",
            "/system/bin/failsafe/su",
            "/data/local/su",
            "/su/bin/su"
        )

        return rootPaths.any { File(it).exists() }
    }

    private fun isEmulator(): Boolean {
        val fingerprint = android.os.Build.FINGERPRINT.lowercase()
        val model = android.os.Build.MODEL.lowercase()
        val product = android.os.Build.PRODUCT.lowercase()
        return fingerprint.startsWith("generic") ||
            fingerprint.contains("emulator") ||
            model.contains("google_sdk") ||
            model.contains("emulator") ||
            model.contains("android sdk built for") ||
            product.contains("sdk") ||
            product.contains("emulator")
    }

    private fun fetchInstallReferrer(result: MethodChannel.Result) {
        if (BuildConfig.FLAVOR == "jio" || packageManager.hasSystemFeature("android.software.leanback")) {
            result.success(null)
            return
        }

        val completed = java.util.concurrent.atomic.AtomicBoolean(false)
        fun safeResult(value: String?) {
            if (completed.compareAndSet(false, true)) {
                runOnUiThread {
                    try {
                        result.success(value)
                    } catch (_: Exception) {}
                }
            }
        }

        try {
            val referrerClient = InstallReferrerClient.newBuilder(this).build()
            referrerClient.startConnection(object : InstallReferrerStateListener {
                override fun onInstallReferrerSetupFinished(responseCode: Int) {
                    when (responseCode) {
                        InstallReferrerClient.InstallReferrerResponse.OK -> {
                            try {
                                val response: ReferrerDetails = referrerClient.installReferrer
                                val referrerUrl = response.installReferrer
                                try { referrerClient.endConnection() } catch (_: Exception) {}
                                safeResult(referrerUrl)
                            } catch (e: Exception) {
                                try { referrerClient.endConnection() } catch (_: Exception) {}
                                safeResult(null)
                            }
                        }
                        else -> {
                            try { referrerClient.endConnection() } catch (_: Exception) {}
                            safeResult(null)
                        }
                    }
                }

                override fun onInstallReferrerServiceDisconnected() {
                    safeResult(null)
                }
            })
        } catch (e: Exception) {
            safeResult(null)
        }
    }
}
