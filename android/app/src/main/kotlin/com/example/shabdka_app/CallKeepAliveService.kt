package com.example.shabdka_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/**
 * Task 54 hotfix — voice-call keep-alive foreground service.
 *
 * On Android 11+, once the screen locks (or the app leaves the foreground)
 * a plain background app loses microphone access: the OS silences the
 * recorder mid-call. Holding a foreground service of type "microphone"
 * (started while the app is still in the foreground, i.e. during the call)
 * keeps the mic + CPU alive for the whole call.
 *
 * Started/stopped from voice_call_screen.dart via the
 * "shabdika/call_keepalive" MethodChannel in MainActivity.
 */
class CallKeepAliveService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        goForeground()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun goForeground() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID, "Voice calls",
                    NotificationManager.IMPORTANCE_LOW
                )
            )
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification: Notification = builder
            .setContentTitle("Shabdika call in progress")
            .setContentText("Your call continues — tap to return.")
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // API 30+: declare the microphone type so background mic access
            // survives the screen lock (Android 11+ requirement).
            startForeground(
                NOTIF_ID, notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            )
        } else {
            startForeground(NOTIF_ID, notification)
        }
    }

    companion object {
        const val CHANNEL_ID = "shabdika_call_keepalive"
        const val NOTIF_ID = 4711
        const val ACTION_STOP = "com.example.shabdka_app.action.STOP_CALL_KEEPALIVE"
    }
}
