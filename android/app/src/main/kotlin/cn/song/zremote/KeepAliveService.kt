package cn.song.zremote

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager

class KeepAliveService : Service() {

    companion object {
        @Volatile
        var isRunning = false
            private set

        @Volatile
        var lastStartBlocked = false
            private set

        @Volatile
        private var currentTitle: String = "LLink 后台守护中"

        @Volatile
        private var currentBody: String = "正在保持会话监控与事件通知"

        private const val CHANNEL_ID = "zr_keep"
        private const val ALERT_CHANNEL_ID = "zr_alert"
        private const val NOTIFICATION_ID = 901
        private const val WAKE_LOCK_TAG = "zremote:keepalive"
        private const val RETRY_MS = 2000L

        fun start(context: Context) {
            context.startForegroundService(
                Intent(context, KeepAliveService::class.java),
            )
        }

        fun updateStatus(context: Context, title: String, body: String) {
            val nextTitle = title.ifEmpty { "LLink 后台守护中" }.take(80)
            val nextBody = body.ifEmpty { "正在保持会话监控与事件通知" }.take(140)
            if (nextTitle == currentTitle && nextBody == currentBody) return
            currentTitle = nextTitle
            currentBody = nextBody
            if (!isRunning) return
            try {
                val manager =
                    context.getSystemService(NOTIFICATION_SERVICE) as NotificationManager
                ensureKeepChannel(manager)
                manager.notify(
                    NOTIFICATION_ID,
                    createOngoingNotification(context, currentTitle, currentBody),
                )
            } catch (_: Exception) {
            }
        }

        fun postAlert(context: Context, id: Int, title: String, body: String) {
            try {
                val manager =
                    context.getSystemService(NOTIFICATION_SERVICE) as NotificationManager
                if (Build.VERSION.SDK_INT >= 26) {
                    manager.createNotificationChannel(
                        NotificationChannel(
                            ALERT_CHANNEL_ID,
                            "远控审批与任务提醒",
                            NotificationManager.IMPORTANCE_DEFAULT,
                        ).apply {
                            description = "远端 AI 等待审批确认或后台任务完成时提醒"
                        },
                    )
                }
                val contentIntent = PendingIntent.getActivity(
                    context,
                    id,
                    Intent(context, MainActivity::class.java),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
                val builder = if (Build.VERSION.SDK_INT >= 26) {
                    Notification.Builder(context, ALERT_CHANNEL_ID)
                } else {
                    @Suppress("DEPRECATION")
                    Notification.Builder(context)
                }
                val notification = builder
                    .setContentTitle(title.take(80))
                    .setContentText(body.take(160))
                    .setSmallIcon(R.drawable.ic_notification)
                    .setContentIntent(contentIntent)
                    .setAutoCancel(true)
                    .build()
                manager.notify(id, notification)
            } catch (_: Exception) {
            }
        }

        private fun ensureKeepChannel(manager: NotificationManager) {
            if (Build.VERSION.SDK_INT >= 26) {
                manager.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_ID,
                        "后台守护",
                        NotificationManager.IMPORTANCE_LOW,
                    ).apply {
                        description = "保持会话监控运行所需的常驻通知"
                        setShowBadge(false)
                    },
                )
            }
        }

        private fun createOngoingNotification(
            context: Context,
            title: String,
            body: String,
        ): Notification {
            val contentIntent = PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            return builder
                .setContentTitle(title)
                .setContentText(body)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentIntent(contentIntent)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build()
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                Intent.ACTION_SCREEN_OFF -> holdWakeLock()
                Intent.ACTION_SCREEN_ON -> releaseWakeLock()
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(screenReceiver, filter, RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(screenReceiver, filter)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        isRunning = true
        if (!promoteToForeground()) {
            _handler.postDelayed(
                {
                    if (isRunning && !promoteToForeground()) stopSelf()
                },
                RETRY_MS,
            )
        }
        if (!powerManager.isInteractive) holdWakeLock()
        return START_STICKY
    }

    private val _handler = Handler(Looper.getMainLooper())

    private fun promoteToForeground(): Boolean = try {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        lastStartBlocked = false
        true
    } catch (e: Exception) {
        lastStartBlocked = true
        false
    }

    override fun onDestroy() {
        _handler.removeCallbacksAndMessages(null)
        try {
            unregisterReceiver(screenReceiver)
        } catch (e: Exception) {
        }
        releaseWakeLock()
        isRunning = false
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private val powerManager: PowerManager
        get() = getSystemService(POWER_SERVICE) as PowerManager

    private fun buildNotification(): Notification {
        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        ensureKeepChannel(manager)
        return createOngoingNotification(this, currentTitle, currentBody)
    }

    @SuppressLint("WakelockTimeout")
    private fun holdWakeLock() {
        val lock = wakeLock ?: powerManager
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKE_LOCK_TAG)
            .also {
                it.setReferenceCounted(false)
                wakeLock = it
            }
        if (!lock.isHeld) lock.acquire()
    }

    private fun releaseWakeLock() {
        wakeLock?.let {
            if (it.isHeld) it.release()
        }
    }
}
