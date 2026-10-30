package com.example.shabdka_app

import android.content.Intent
import android.os.Build
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Task 54 hotfix — exposes a tiny "shabdika/call_keepalive" channel so the
 * Flutter call screen can hold a microphone-type foreground service while a
 * voice call is active (keeps audio alive when the screen locks / the app
 * is backgrounded on Android 11+).
 *
 * Extends AudioServiceActivity (the official audio_service setup — it
 * extends FlutterActivity itself) so the audio_service foreground service
 * keeps working AND this activity is the real manifest launcher, which is
 * what makes the MethodChannel live.
 */
class MainActivity : AudioServiceActivity() {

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
                    else -> result.notImplemented()
                }
            }
    }

    companion object {
        private const val CHANNEL = "shabdika/call_keepalive"
    }
}
