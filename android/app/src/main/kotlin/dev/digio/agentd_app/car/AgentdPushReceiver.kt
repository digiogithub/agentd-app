package dev.digio.agentd_app.car

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.car.app.connection.CarConnection
import androidx.lifecycle.Observer
import dev.digio.agentd_app.MainActivity

/**
 * Sees every FCM message next to firebase_messaging's own receiver (same
 * `com.google.android.c2dm.intent.RECEIVE` broadcast, which it does not
 * consume). Nothing of the message is logged.
 *
 * - Data-only agentd pushes (daemon in Android data mode, agentd
 *   `[push] android_mode = "data"` or the app's `push_register {mode: data}`):
 *   drawn here as a messaging notification with Reply / Mark as read
 *   (Android Auto shows it, Assistant reads and answers it); a `resolved`
 *   push cancels it. With the car engine running, the engine draws instead.
 * - Notification pushes (older daemons): Android draws them in the
 *   background (Android Auto ignores them); with the app on screen FCM shows
 *   nothing, so they are drawn here too (sound and vibration).
 * In both cases, while the phone is in the car, the push wakes the car
 * engine, which reconnects and posts its own notification for the item.
 */
class AgentdPushReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val extras = intent.extras ?: return
        if (extras.getString("v") != "1" || extras.getString("host_ref").isNullOrEmpty()) return
        val app = context.applicationContext
        // The channel FCM falls back to must exist even if the app was not
        // opened since the update (closed app: FCM draws the push).
        CarNotifications.ensureChannel(app)
        val main = Handler(Looper.getMainLooper())
        val hostRef = extras.getString("host_ref")!!
        // Typed approvals (alchemai-sentinel step-up): a plain alert that
        // opens the approval card; never a Reply, never approve from here,
        // and not shown in the car. A human requester has no session.
        val reasonEarly = extras.getString("reason") ?: ""
        if (reasonEarly == "approval" || (reasonEarly == "resolved" && extras.getString("resolves") == "approval")) {
            approvalPush(app, main, extras, hostRef, reasonEarly)
            return
        }
        // Team pushes (team_ask, team_direct...) name a team and no session.
        val team = extras.getString("team")
        if (extras.getString("session").isNullOrEmpty() && !team.isNullOrEmpty()) {
            teamPush(app, main, extras, hostRef, team)
            return
        }
        val session = extras.getString("session") ?: return
        val key = "$hostRef/agentd/$session"
        val reason = extras.getString("reason") ?: ""
        val system = extras.keySet().any { it.startsWith("gcm.notification.") || it.startsWith("gcm.n.") }
        if (reason == "resolved") {
            main.post {
                CarNotifications.cancelPush(app, key, extras.getString("resolves"))
                if (CarEngine.running) CarEngine.call("refresh", null)
            }
            return
        }
        // Data pushes are drawn here; notification pushes too while the app is
        // on screen (FCM shows nothing then, and the user wants the alert).
        if ((!system || MainActivity.visible) && !CarEngine.running) {
            fun field(k: String) = extras.getString(k) ?: extras.getString("gcm.notification.$k") ?: extras.getString("gcm.n.$k") ?: ""
            val title = field("title")
            val body = field("body")
            main.post { CarNotifications.postPush(app, key, session, reason, title, body) }
        }
        if (CarEngine.running) {
            main.post { CarEngine.call("refresh", null) }
            return
        }
        val pending = goAsync()
        main.post {
            val live = CarConnection(app).type
            var done = false
            lateinit var observer: Observer<Int>
            val finish = {
                if (!done) {
                    done = true
                    live.removeObserver(observer)
                    pending.finish()
                }
            }
            observer = Observer { type ->
                if (type == CarConnection.CONNECTION_TYPE_PROJECTION || type == CarConnection.CONNECTION_TYPE_NATIVE) {
                    CarEngine.ensure(app)
                }
                finish()
            }
            live.observeForever(observer)
            main.postDelayed(finish, 3000)
        }
    }

    private fun approvalPush(app: Context, main: Handler, extras: android.os.Bundle, hostRef: String, reason: String) {
        val id = extras.getString("approval_id")?.takeIf { it.isNotEmpty() } ?: return
        val tag = CarNotifications.approvalTag(hostRef, id)
        if (reason == "resolved") {
            main.post { CarNotifications.cancelTag(app, tag) }
            return
        }
        val system = extras.keySet().any { it.startsWith("gcm.notification.") || it.startsWith("gcm.n.") }
        if (system && !MainActivity.visible) return // the system draws it
        fun field(k: String) = extras.getString(k) ?: extras.getString("gcm.notification.$k") ?: extras.getString("gcm.n.$k") ?: ""
        val query = StringBuilder()
        for (k in listOf("host_ref", "reason", "approval_id", "session")) {
            val v = extras.getString(k) ?: continue
            if (v.isEmpty()) continue
            if (query.isNotEmpty()) query.append('&')
            query.append(k).append('=').append(android.net.Uri.encode(v))
        }
        val title = field("title").ifEmpty { "Aprobación pendiente" }
        main.post { CarNotifications.postTeam(app, tag, "agentd-push:?$query", title, field("body")) }
    }

    /**
     * A team push: drawn as a plain notification (no Reply: the answer is in
     * the app) until a `resolved` push for the same item cancels it. Tapping
     * it hands the push data to the app, which opens the Panel or Equipo.
     */
    private fun teamPush(app: Context, main: Handler, extras: android.os.Bundle, hostRef: String, team: String) {
        val reason = extras.getString("reason") ?: ""
        val item = listOf("ask", "message_id", "lease").firstNotNullOfOrNull { extras.getString(it)?.takeIf { v -> v.isNotEmpty() } }
            ?: listOf(extras.getString("group") ?: "", extras.getString("user") ?: "").joinToString("/")
        if (reason == "resolved") {
            val tag = CarNotifications.teamTag(hostRef, team, extras.getString("resolves") ?: "", item)
            main.post { CarNotifications.cancelTag(app, tag) }
            return
        }
        val system = extras.keySet().any { it.startsWith("gcm.notification.") || it.startsWith("gcm.n.") }
        if (system && !MainActivity.visible) return // the system draws it
        fun field(k: String) = extras.getString(k) ?: extras.getString("gcm.notification.$k") ?: extras.getString("gcm.n.$k") ?: ""
        val query = StringBuilder()
        for (k in listOf("host_ref", "reason", "team", "ask", "message_id", "group", "user", "lease", "resource", "cause")) {
            val v = extras.getString(k) ?: continue
            if (v.isEmpty()) continue
            if (query.isNotEmpty()) query.append('&')
            query.append(k).append('=').append(android.net.Uri.encode(v))
        }
        val key = "agentd-push:?$query"
        val tag = CarNotifications.teamTag(hostRef, team, reason, item)
        val title = field("title").ifEmpty { "Equipo $team" }
        val body = field("body")
        main.post { CarNotifications.postTeam(app, tag, key, title, body) }
    }
}
