package com.filmytell.ott

import android.app.UiModeManager
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Bundle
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
    private val installReferrerChannel = "com.filmytell.ott/install_referrer"
    private val orientationChannel = "com.filmytell.ott/orientation"
    private var uprightListener: OrientationEventListener? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Phones: portrait for the whole app, whatever the auto-rotate
        // setting. Only media player pages widen it (see
        // allowPlayerRotationWhenSideways); leaving them locks portrait
        // again. TV and large screens keep their default orientation.
        if (isPhoneSized()) {
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        }
        super.onCreate(savedInstanceState)

        // Keep the screen awake during playback-heavy sessions.
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    override fun onDestroy() {
        uprightListener?.disable()
        uprightListener = null
        super.onDestroy()
    }

    /** A phone: not a TV / leanback device and smallest width < 600dp. */
    private fun isPhoneSized(): Boolean {
        val uiMode = getSystemService(UI_MODE_SERVICE) as? UiModeManager
        val isTv = uiMode?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        return !isTv && resources.configuration.smallestScreenWidthDp < 600
    }

    /**
     * Leaving a player. Phones stay portrait-only (regular screens never
     * rotate); non-phones (TV, tablets) return to the system orientation as
     * before.
     */
    private fun releasePortraitWhenUpright() {
        cancelOrientationListener()
        if (!isPhoneSized()) {
            requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            return
        }
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
    }

    /**
     * A full-screen player opened in landscape (its existing start). Once
     * the phone is physically held sideways, also allow rotating back to
     * portrait (and between landscapes) for the rest of playback, honouring
     * the system auto-rotate lock (FULL_USER). Ignored if the app has left
     * the landscape request meanwhile (player closed). Phones only.
     */
    private fun allowPlayerRotationWhenSideways() {
        cancelOrientationListener()
        if (!isPhoneSized()) return
        val listener = object : OrientationEventListener(this) {
            override fun onOrientationChanged(degrees: Int) {
                if (degrees == ORIENTATION_UNKNOWN) return
                val sideways = degrees in 60..120 || degrees in 240..300
                if (!sideways) return
                disable()
                if (uprightListener === this) uprightListener = null
                if (requestedOrientation in landscapeRequests) {
                    requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_FULL_USER
                }
            }
        }
        if (listener.canDetectOrientation()) {
            uprightListener = listener
            listener.enable()
        }
    }

    private val landscapeRequests = setOf(
        ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE,
        ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE,
        ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE,
        ActivityInfo.SCREEN_ORIENTATION_REVERSE_LANDSCAPE,
    )

    private fun cancelOrientationListener() {
        uprightListener?.disable()
        uprightListener = null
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
                "allowPlayerRotationWhenSideways" -> {
                    allowPlayerRotationWhenSideways()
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
                            "osVersion" to "Android ${android.os.Build.VERSION.RELEASE}"
                        )
                    )
                }
                else -> result.notImplemented()
            }
        }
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
        try {
            val referrerClient = InstallReferrerClient.newBuilder(this).build()
            referrerClient.startConnection(object : InstallReferrerStateListener {
                override fun onInstallReferrerSetupFinished(responseCode: Int) {
                    when (responseCode) {
                        InstallReferrerClient.InstallReferrerResponse.OK -> {
                            try {
                                val response: ReferrerDetails = referrerClient.installReferrer
                                val referrerUrl = response.installReferrer
                                referrerClient.endConnection()
                                runOnUiThread {
                                    result.success(referrerUrl)
                                }
                            } catch (e: Exception) {
                                try { referrerClient.endConnection() } catch (_: Exception) {}
                                runOnUiThread {
                                    result.success(null)
                                }
                            }
                        }
                        else -> {
                            try { referrerClient.endConnection() } catch (_: Exception) {}
                            runOnUiThread {
                                result.success(null)
                            }
                        }
                    }
                }

                override fun onInstallReferrerServiceDisconnected() {
                    // Disconnected - no further action needed
                }
            })
        } catch (e: Exception) {
            result.success(null)
        }
    }
}
