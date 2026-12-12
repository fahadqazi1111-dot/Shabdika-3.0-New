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
        // Revision 5 — the same service now also keeps VOICE ROOMS alive.
        // The mode decides the notification text; the foreground-service type
        // stays "microphone" either way (users speak in rooms too).
        if (intent?.action == ACTION_STOP || intent?.action == ACTION_STOP_ROOM) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        } else {
            roomMode = intent?.action == ACTION_START_ROOM
            goForeground()
        }
        return START_NOT_STICKY
    }

    // True while serving a VOICE ROOM (vs a 1:1 call) — only the copy differs.
    private var roomMode = false

    private fun goForeground() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID, if (roomMode) "Voice rooms" else "Voice calls",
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
            .setContentTitle(
                if (roomMode) "Shabdika voice room active"
                else "Shabdika call in progress")
            .setContentText(
                if (roomMode) "Your room keeps running in the background — tap to return."
                else "Your call continues — tap to return.")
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
        // Revision 5 — voice-room keep-alive actions.
        const val ACTION_START_ROOM = "com.example.shabdka_app.action.START_ROOM_KEEPALIVE"
        const val ACTION_STOP_ROOM = "com.example.shabdka_app.action.STOP_ROOM_KEEPALIVE"
    }
}
