package com.benjaminissa.issareader.app.platform

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.ui.Symbols
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Keeps the app's process running while the reader signs in with ChatGPT in
 * their browser.
 *
 * With the browser in front the app has nothing on screen, and from Android
 * 11 a process in that state is frozen within seconds: its threads stop, and
 * the loopback listener OpenAI's redirect lands on (`OpenAiLoopbackListener`)
 * would not answer until the reader found their own way back. A foreground
 * service is what tells the system the process is still doing something the
 * reader asked for. It does no work of its own — the listener and the wait
 * are `OpenAiBrowserAuth`'s — and lasts only as long as the sign-in: started
 * as the listener starts, stopped on every way out.
 *
 * Declared as data sync, like the downloads' service: a short network
 * exchange the reader started. Its notification says what is being waited for.
 */
class OpenAiSignInService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val entered = try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification(this), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            true
        } catch (error: Exception) {
            // The system would not allow it: the app is no longer in front,
            // or the day's allowance for data-sync services is spent.
            IssaLog.error("openai sign-in service refused", mapOf("kind" to error.javaClass.simpleName))
            false
        }
        ForegroundServiceHold.entered(entered)
        if (!entered) stopSelf()
        // Not restarted if the process dies: there would be no sign-in to wait for.
        return START_NOT_STICKY
    }

    /** Android 15 ends a data-sync service that has used its allowance, and expects it to stop when told. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        IssaLog.info("openai sign-in service timed out")
        stopSelf()
    }

    companion object {
        internal const val CHANNEL = "signin"
        internal const val CHANNEL_NAME = "Sign-in"
        /**
         * Its own, and not the search model download's (`0x15A1`) or a
         * book download's (`0x15A0`). It had the model download's, so a
         * sign-in and a model download running together shared one
         * notification: it said whichever was posted last, and the first of
         * the two to stop took it away from the other.
         */
        internal const val NOTIFICATION_ID = 0x15A2
        internal const val WAITING = "Waiting for ChatGPT sign-in…"

        internal fun notification(context: Context): Notification {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (manager.getNotificationChannel(CHANNEL) == null) {
                manager.createNotificationChannel(NotificationChannel(CHANNEL, CHANNEL_NAME, NotificationManager.IMPORTANCE_LOW))
            }
            return NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(Symbols.key)
                .setContentTitle(WAITING)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
                .build()
        }
    }
}

/**
 * [OpenAiSignInService], held for one sign-in.
 *
 * Started with the app in front — the reader has just pressed the button —
 * and waited for until it has entered the foreground, so the browser is not
 * opened over a process nothing is keeping. Refused, or not there within
 * [START_WAIT_MILLIS], is no hold, and the sign-in does not start.
 */
internal class ForegroundServiceHold(private val context: Context) : ProcessHold {
    override suspend fun acquire(): AutoCloseable? {
        val intent = Intent(context, OpenAiSignInService::class.java)
        val entering = CompletableDeferred<Boolean>()
        synchronized(lock) {
            holds += 1
            waiting += entering
        }
        val entered = try {
            if (context.startService(intent) == null) {
                false
            } else {
                withTimeoutOrNull(START_WAIT_MILLIS) { entering.await() } ?: false
            }
        } catch (cancelled: CancellationException) {
            release(intent, entering)
            throw cancelled
        } catch (error: Exception) {
            // IllegalStateException when the app may not start a service from where it is.
            IssaLog.error("openai sign-in service did not start", mapOf("kind" to error.javaClass.simpleName))
            false
        }
        if (!entered) {
            release(intent, entering)
            return null
        }
        val released = AtomicBoolean(false)
        return AutoCloseable { if (released.compareAndSet(false, true)) release(intent, entering) }
    }

    /**
     * Counted, so a sign-in started as another is being cancelled does not
     * have its service stopped by the first one's way out.
     */
    private fun release(intent: Intent, entering: CompletableDeferred<Boolean>) {
        val last = synchronized(lock) {
            waiting -= entering
            holds -= 1
            holds == 0
        }
        if (last) runCatching { context.stopService(intent) }
    }

    companion object {
        /** How long the service has to enter the foreground: it is started on the main thread, which is free. */
        const val START_WAIT_MILLIS = 10_000L

        private val lock = Any()
        private var holds = 0
        private val waiting = ArrayList<CompletableDeferred<Boolean>>()

        /** The service's word on whether it entered the foreground, for everything waiting on it. */
        internal fun entered(entered: Boolean) {
            val told = synchronized(lock) { ArrayList(waiting).also { waiting.clear() } }
            for (entering in told) entering.complete(entered)
        }
    }
}
