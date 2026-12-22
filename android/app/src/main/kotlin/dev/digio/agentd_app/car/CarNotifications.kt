package dev.digio.agentd_app.car

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.Person
import androidx.core.app.RemoteInput
import dev.digio.agentd_app.MainActivity
import dev.digio.agentd_app.R

/**
 * Messaging notifications of the car engine: one per open question or
 * terminal menu, in the form Android Auto shows and Google Assistant reads
 * aloud (MessagingStyle + a Reply action with RemoteInput + Mark as read,
 * neither opening a UI). A dictated reply goes to CarReplyReceiver.
 *
 * Reply only exists in the car (José, 2026-12-05): on the phone a question
 * is answered by opening the app, behind its lock. A notification drawn
 * outside Android Auto has no Reply; CarReplyReceiver refuses a reply sent
 * from one drawn in the car once the car is gone.
 */
object CarNotifications {
    /**
     * Questions and permission dialogs: sound + a short vibration. The first
     * channel (`agentd_attention`) had no vibration and Android never changes
     * a created channel, so it is replaced: the daemons still name
     * `agentd_attention` in their pushes and FCM then falls back to the
     * manifest default, this one.
     */
    const val CHANNEL = "agentd_alerts"
    private const val LEGACY_CHANNEL = "agentd_attention"
    private val VIBRATION = longArrayOf(0, 180, 120, 180)
    const val ID = 7502
    const val KEY_REPLY = "agentd_reply"
    const val EXTRA_TAG = "agentd_tag"
    const val EXTRA_KEY = "agentd_key"
    const val EXTRA_SESSION = "agentd_session_name"
    const val ACTION_REPLY = "dev.digio.agentd.car.REPLY"
    const val ACTION_READ = "dev.digio.agentd.car.READ"

    private val posted = linkedSetOf<String>()

    private fun me() = Person.Builder().setKey("me").setName("Tú").build()

    private fun agent(key: String, name: String) = Person.Builder().setKey(key).setName(name).setBot(true).build()

    fun ensureChannel(ctx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = ctx.getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(LEGACY_CHANNEL) != null) nm.deleteNotificationChannel(LEGACY_CHANNEL)
        if (nm.getNotificationChannel(CHANNEL) != null) return
        val ch = NotificationChannel(CHANNEL, "Decisiones pendientes", NotificationManager.IMPORTANCE_HIGH)
        ch.description = "Un agente te pregunta o pide permiso: suena y vibra"
        ch.enableVibration(true)
        ch.vibrationPattern = VIBRATION
        ch.setSound(
            RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION),
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION_COMMUNICATION_INSTANT)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build(),
        )
        nm.createNotificationChannel(ch)
    }

    /** Tag of a notification drawn from a daemon's data push. */
    fun pushTag(sessionKey: String, reason: String) = "push/$sessionKey/$reason"

    /**
     * A data-only push of a daemon (agentd `[push] android_mode = "data"`):
     * drawn here, with the same Reply / Mark as read, until the car engine
     * posts its own (richer) notification for that session or the daemon
     * says it is resolved.
     */
    fun postPush(ctx: Context, sessionKey: String, session: String, reason: String, title: String, body: String) {
        val text = listOf(title, body).filter { it.isNotBlank() }.joinToString("\n").ifEmpty { session }
        show(ctx, pushTag(sessionKey, reason), sessionKey, session, "", listOf(text to agent(sessionKey, session)))
    }

    /** Cancels the data-push notifications of [sessionKey] ([reason] null = every reason). */
    fun cancelPush(ctx: Context, sessionKey: String, reason: String?) {
        val prefix = if (reason == null) "push/$sessionKey/" else pushTag(sessionKey, reason)
        val nm = ctx.getSystemService(NotificationManager::class.java)
        for (n in nm.activeNotifications) {
            val tag = n.tag ?: continue
            if (n.id == ID && (if (reason == null) tag.startsWith(prefix) else tag == prefix)) nm.cancel(tag, ID)
        }
    }

    /** Tag of a team push's notification (one per team item and reason). */
    fun teamTag(hostRef: String, team: String, reason: String, item: String) = "team/$hostRef/$team/$reason/$item"

    /** Tag of a typed approval's notification. */
    fun approvalTag(hostRef: String, id: String) = "approval/$hostRef/$id"

    /**
     * A team push (no session): a plain alert whose tap reports [openKey]
     * (the push data as `agentd-push:?...`) to the app.
     */
    fun postTeam(ctx: Context, tag: String, openKey: String, title: String, body: String) {
        ensureChannel(ctx)
        val open = PendingIntent.getActivity(
            ctx, tag.hashCode(),
            Intent(ctx, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(MainActivity.EXTRA_SESSION, openKey),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val n = NotificationCompat.Builder(ctx, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_agentd)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setDefaults(NotificationCompat.DEFAULT_SOUND)
            .setVibrate(VIBRATION)
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try {
            NotificationManagerCompat.from(ctx).notify(tag, ID, n)
        } catch (_: SecurityException) {
            // POST_NOTIFICATIONS not granted.
        }
    }

    fun cancelTag(ctx: Context, tag: String) = NotificationManagerCompat.from(ctx).cancel(tag, ID)

    fun post(ctx: Context, m: Map<String, Any?>) {
        val tag = m["tag"] as? String ?: return
        val key = m["sessionKey"] as? String ?: return
        // The car engine's notice replaces what a data push drew for this session.
        if (!tag.startsWith("talk/")) cancelPush(ctx, key, null)
        val session = m["session"] as? String ?: key
        val host = m["host"] as? String ?: ""
        val text = m["text"] as? String ?: ""
        show(ctx, tag, key, session, host, listOf(text to agent(key, session)))
        posted.add(tag)
    }

    /** After a reply: the conversation with the driver's words and the outcome. */
    fun update(ctx: Context, tag: String, key: String, session: String, said: String, outcome: String) {
        show(ctx, tag, key, session, "", listOf(said to null, outcome to agent(key, session)), alert = false)
    }

    private fun show(
        ctx: Context,
        tag: String,
        key: String,
        session: String,
        host: String,
        messages: List<Pair<String, Person?>>,
        alert: Boolean = true,
    ) {
        ensureChannel(ctx)
        val now = System.currentTimeMillis()
        val style = NotificationCompat.MessagingStyle(me())
            .setConversationTitle(if (host.isEmpty()) session else "$session · $host")
            .setGroupConversation(false)
        messages.forEachIndexed { i, (t, who) ->
            style.addMessage(NotificationCompat.MessagingStyle.Message(t, now + i, who))
        }
        val code = tag.hashCode()
        val base = Intent(ctx, CarReplyReceiver::class.java)
            .putExtra(EXTRA_TAG, tag)
            .putExtra(EXTRA_KEY, key)
            .putExtra(EXTRA_SESSION, session)
        val replyFlags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
        val replyIntent = PendingIntent.getBroadcast(ctx, code, Intent(base).setAction(ACTION_REPLY), replyFlags)
        val readIntent = PendingIntent.getBroadcast(
            ctx, code, Intent(base).setAction(ACTION_READ),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val reply = NotificationCompat.Action.Builder(R.drawable.ic_stat_agentd, "Responder", replyIntent)
            .addRemoteInput(RemoteInput.Builder(KEY_REPLY).setLabel("Responder a $session").build())
            .setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_REPLY)
            .setShowsUserInterface(false)
            .build()
        val read = NotificationCompat.Action.Builder(R.drawable.ic_stat_agentd, "Marcar como leído", readIntent)
            .setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_MARK_AS_READ)
            .setShowsUserInterface(false)
            .build()
        val open = PendingIntent.getActivity(
            ctx, code,
            Intent(ctx, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(MainActivity.EXTRA_SESSION, key),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val n = NotificationCompat.Builder(ctx, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_agentd)
            .setStyle(style)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setDefaults(NotificationCompat.DEFAULT_SOUND)
            .setVibrate(VIBRATION)
            .setContentIntent(open)
            .setAutoCancel(true)
            .setOnlyAlertOnce(!alert)
            .apply { if (CarEngine.inCar(ctx)) addAction(reply) }
            .addInvisibleAction(read)
            .build()
        try {
            NotificationManagerCompat.from(ctx).notify(tag, ID, n)
        } catch (_: SecurityException) {
            // POST_NOTIFICATIONS not granted: the car screens still show it.
        }
    }

    fun cancel(ctx: Context, tag: String) {
        posted.remove(tag)
        NotificationManagerCompat.from(ctx).cancel(tag, ID)
    }

    fun cancelAll(ctx: Context) {
        posted.toList().forEach { cancel(ctx, it) }
    }
}
