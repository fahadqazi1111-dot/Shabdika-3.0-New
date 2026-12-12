package com.example.shabdka_app

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.view.WindowManager
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Task 54 hotfix — exposes a tiny "shabdika/call_keepalive" channel so the
 * Flutter call screen can hold a microphone-type foreground service while a
 * voice call is active (keeps audio alive when the screen locks / the app
 * is backgrounded on Android 11+).
 *
 * Shabdika 3.0 — adds the "shabdika/secure_window" channel powering the
 * disappearing-messages screenshot protection:
 *   • setSecure(enabled)  → adds/clears WindowManager FLAG_SECURE on this
 *     activity's window. With the flag set, the OS blocks screenshots AND
 *     screen recording (the recents thumbnail is blanked too) — the same
 *     mechanism banking apps use.
 *   • observeScreenshots  → registers an Activity.ScreenCaptureCallback
 *     (Android 14+/API 34+). Every time the user STILL manages to trigger a
 *     capture (e.g. the flag was cleared by the OS), Flutter receives an
 *     "onScreenshotAttempt" callback and shows
 *     "You can't take screenshots in disappearing message mode."
 *
 * Extends AudioServiceActivity (the official audio_service setup — it
 * extends FlutterActivity itself) so the audio_service foreground service
 * keeps working AND this activity is the real manifest launcher, which is
 * what makes the MethodChannel live.
 */
class MainActivity : AudioServiceActivity() {

    private var secureChannel: MethodChannel? = null

    // NOTE: Activity.ScreenCaptureCallback is an INTERFACE (API 34), so the
    // anonymous object must NOT use constructor parentheses — that is exactly
    // the "This type does not have a constructor" release-build failure.
    private var screenCaptureCallback: Activity.ScreenCaptureCallback? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        try {
                            val intent = Intent(this, CallKeepAliveService::class.java)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("START_FAILED", e.message, null)
                        }
                    }
                    "stop" -> {
                        try {
                            val intent = Intent(this, CallKeepAliveService::class.java)
                            intent.action = CallKeepAliveService.ACTION_STOP
                            startService(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("STOP_FAILED", e.message, null)
                        }
                    }
                    // Revision 5 — voice-room keep-alive: the same microphone
                    // foreground service, "Voice room active" notification.
                    // Keeps the room's mic + session alive while the app is
                    // minimised or the screen is locked.
                    "startRoom" -> {
                        try {
                            val intent = Intent(this, CallKeepAliveService::class.java)
                            intent.action = CallKeepAliveService.ACTION_START_ROOM
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("START_ROOM_FAILED", e.message, null)
                        }
                    }
                    "stopRoom" -> {
                        try {
                            val intent = Intent(this, CallKeepAliveService::class.java)
                            intent.action = CallKeepAliveService.ACTION_STOP_ROOM
                            startService(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("STOP_ROOM_FAILED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // ── Shabdika 3.0 — screenshot protection channel ──
        secureChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SECURE_CHANNEL)
        secureChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecure" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    try {
                        window?.let { w ->
                            if (enabled) {
                                w.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            } else {
                                w.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            }
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SECURE_FAILED", e.message, null)
                    }
                }
                "observeScreenshots" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= 34) {
                            val callback = object : Activity.ScreenCaptureCallback {
                                override fun onScreenCaptured() {
                                    secureChannel?.invokeMethod("onScreenshotAttempt", null)
                                }
                            }
                            screenCaptureCallback = callback
                            registerScreenCaptureCallback(mainExecutor, callback)
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        // Older Android versions: FLAG_SECURE already prevents
                        // screenshots (they come out black) — no callback needed.
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        // Release the screenshot-observation callback registered in
        // configureFlutterEngine — otherwise the Activity leaks after rotation.
        if (Build.VERSION.SDK_INT >= 34) {
            screenCaptureCallback?.let { unregisterScreenCaptureCallback(it) }
            screenCaptureCallback = null
        }
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "shabdika/call_keepalive"
        private const val SECURE_CHANNEL = "shabdika/secure_window"
    }
}
