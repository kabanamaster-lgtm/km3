package com.example.km_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder

/** Foreground media service that keeps KM audio alive outside the Activity. */
class KMPlaybackService : Service() {
    companion object {
        private const val CHANNEL_ID = "km_music_playback"
        private const val NOTIFICATION_ID = 4107
        private const val ACTION_PLAY = "com.example.km_app.action.PLAY"
        private const val ACTION_PAUSE = "com.example.km_app.action.PAUSE"
        private const val ACTION_REFRESH = "com.example.km_app.action.REFRESH"
        private const val EXTRA_TITLE = "km_title"
        private const val EXTRA_ARTIST = "km_artist"

        fun start(context: Context, title: String, artist: String) {
            val intent = Intent(context, KMPlaybackService::class.java).apply {
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_ARTIST, artist)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) context.startForegroundService(intent)
            else context.startService(intent)
        }

        fun refresh(context: Context) {
            context.startService(Intent(context, KMPlaybackService::class.java).setAction(ACTION_REFRESH))
        }
    }

    private var mediaSession: MediaSession? = null
    private var trackTitle = "KM Music"
    private var trackArtist = ""

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
        mediaSession = MediaSession(this, "KM Music").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() {
                    KMNativePlayer.resume()
                    updateNotification()
                }
                override fun onPause() {
                    KMNativePlayer.pause()
                    updateNotification()
                }
                override fun onStop() {
                    KMNativePlayer.stop()
                    stopForegroundCompat()
                    stopSelf()
                }
            })
            isActive = true
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PLAY -> KMNativePlayer.resume()
            ACTION_PAUSE -> KMNativePlayer.pause()
            ACTION_REFRESH -> {
                updateNotification()
                return START_STICKY
            }
        }
        trackTitle = intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() } ?: trackTitle
        trackArtist = intent?.getStringExtra(EXTRA_ARTIST)?.takeIf { it.isNotBlank() } ?: trackArtist
        mediaSession?.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, trackTitle)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, trackArtist)
                .build()
        )
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        updatePlaybackState()
        return START_STICKY
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Reprodução KM", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Controlos da música em reprodução na KM"
                    setShowBadge(false)
                }
            )
        }
    }

    private fun actionIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, KMPlaybackService::class.java).setAction(action)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
        return PendingIntent.getService(this, requestCode, intent, flags)
    }

    private fun buildNotification(): Notification {
        val playing = KMNativePlayer.isPlaying()
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val contentIntent = launchIntent?.let {
            PendingIntent.getActivity(this, 0, it.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        }
        val action = if (playing) {
            Notification.Action.Builder(android.R.drawable.ic_media_pause, "Pausar", actionIntent(ACTION_PAUSE, 1)).build()
        } else {
            Notification.Action.Builder(android.R.drawable.ic_media_play, "Reproduzir", actionIntent(ACTION_PLAY, 2)).build()
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(this, CHANNEL_ID)
            else Notification.Builder(this)
        builder.setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(trackTitle)
            .setContentText(trackArtist.ifBlank { "KM Music" })
            .setContentIntent(contentIntent)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(action)
        mediaSession?.sessionToken?.let { token ->
            builder.setStyle(Notification.MediaStyle().setMediaSession(token).setShowActionsInCompactView(0))
        }
        return builder.build()
    }

    private fun updatePlaybackState() {
        val playing = KMNativePlayer.isPlaying()
        val actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_STOP
        mediaSession?.setPlaybackState(
            PlaybackState.Builder().setActions(actions)
                .setState(if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                    KMNativePlayer.positionMs(), if (playing) 1f else 0f)
                .build()
        )
    }

    private fun updateNotification() {
        updatePlaybackState()
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(NOTIFICATION_ID, buildNotification())
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE)
        else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        mediaSession?.isActive = false
        mediaSession?.release()
        mediaSession = null
        super.onDestroy()
    }
}
