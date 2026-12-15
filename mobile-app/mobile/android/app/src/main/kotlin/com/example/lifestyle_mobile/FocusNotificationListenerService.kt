package com.example.lifestyle_mobile

import android.app.Notification
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationCompat

class FocusNotificationListenerService : NotificationListenerService() {
    @Volatile private var listenerConnected = false

    override fun onCreate() {
        super.onCreate()
        instance = this
        FocusShieldEvents.onSessionEnded = {
            replies.clear()
            releaseSnoozedInternal()
        }
        FocusShieldSessionStore(this).rearmAfterBoot()
    }
    override fun onListenerConnected() {
        super.onListenerConnected()
        instance = this
        listenerConnected = true
        FocusShieldSessionStore(this).rearmAfterBoot()
        if (FocusShieldSessionStore(this).current().active) {
            snoozeActiveBlockedInternal()
        } else {
            // Session ended while this listener was disconnected (or the
            // process died): bring back what we snoozed instead of leaving
            // it hidden until the original end time.
            releaseSnoozedInternal()
        }
    }

    /** Mutes a blocked package's notification until the session ends by
     *  snoozing it; it reappears after focus instead of being deleted. */
    private fun snoozeIfBlocked(sbn: StatusBarNotification): Boolean {
        val store = FocusShieldSessionStore(this)
        val state = store.current()
        if (!state.active || sbn.packageName == packageName ||
            sbn.packageName !in state.blockedPackages) return false
        val duration = (state.endTimestampMs - System.currentTimeMillis())
            .coerceAtLeast(1)
        return try {
            snoozeNotification(sbn.key, duration)
            rememberSnoozed(sbn.key)
            replies.remove(sbn.key)
            FocusShieldEvents.removeNotification(sbn.key)
            true
        } catch (_: RuntimeException) { false }
    }
    // Keys only (package/id/tag, no content), persisted so an early end
    // after process death can still release exactly what we snoozed.
    private fun snoozedPrefs() =
        getSharedPreferences("focus_shield_prefs", Context.MODE_PRIVATE)
    private fun rememberSnoozed(key: String) {
        val prefs = snoozedPrefs()
        val keys = (prefs.getStringSet(SNOOZED_KEYS, emptySet()) ?: emptySet())
            .toMutableSet()
        if (keys.size >= MAX_SNOOZED_KEYS) keys.remove(keys.first())
        keys.add(key)
        prefs.edit().putStringSet(SNOOZED_KEYS, keys).apply()
    }
    /** Early end: Android has no public unsnooze API, but re-snoozing an
     *  already-snoozed notification reschedules it (Android 11+), so a
     *  1 ms re-snooze brings it back now instead of at the original end. */
    internal fun releaseSnoozedInternal() {
        // Keep persisted keys if disconnected so onListenerConnected() can
        // release them once the system rebinds.
        if (!listenerConnected) return
        val prefs = snoozedPrefs()
        val keys = prefs.getStringSet(SNOOZED_KEYS, emptySet())?.toSet() ?: emptySet()
        if (keys.isEmpty()) return
        for (key in keys) {
            try { snoozeNotification(key, 1) } catch (_: RuntimeException) {
                // Notification already gone or listener not ready; the
                // original snooze expiry remains the fallback.
            }
        }
        prefs.edit().remove(SNOOZED_KEYS).apply()
    }
    internal fun snoozeActiveBlockedInternal() {
        try {
            activeNotifications?.forEach { snoozeIfBlocked(it) }
        } catch (_: RuntimeException) { /* Listener not ready yet. */ }
    }
    override fun onNotificationPosted(sbn: StatusBarNotification) {
        try { capture(sbn) } catch (_: RuntimeException) {
            replies.remove(sbn.key)
            FocusShieldEvents.removeNotification(sbn.key)
        }
    }
    private fun capture(sbn: StatusBarNotification) {
        // Blocked apps: mute first, never surface content in the inbox.
        if (snoozeIfBlocked(sbn)) return
        FocusShieldSessionStore(this).withActiveSession { sessionId -> captureActive(sbn, sessionId) }
    }
    private fun captureActive(sbn: StatusBarNotification, sessionId: String) {
        // Reject unsupported packages, including all SMS apps, before reading
        // any notification content or retaining a reply action.
        if (sbn.packageName == packageName || !FocusMessageSources.isSupported(sbn.packageName)) return
        val notification = sbn.notification
        if ((notification.flags and (Notification.FLAG_GROUP_SUMMARY or Notification.FLAG_ONGOING_EVENT)) != 0) return
        val messaging = NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(notification)
        if (notification.category != Notification.CATEGORY_MESSAGE && messaging == null) return
        val action = notification.actions?.firstOrNull { candidate -> candidate.remoteInputs?.any { it.allowFreeFormInput } == true }
        val evicted = replies.put(sbn.key, CachedReply(sessionId, action, System.currentTimeMillis()))
        if (evicted != null) {
            FocusShieldEvents.removeNotification(evicted)
            FocusShieldEvents.emit(mapOf("type" to "removed", "key" to evicted, "sessionId" to sessionId))
        }
        val last = messaging?.messages?.lastOrNull()
        val sender = last?.person?.name?.toString() ?: notification.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
        val text = last?.text?.toString() ?: notification.extras.getCharSequence(Notification.EXTRA_TEXT)?.toString() ?: ""
        FocusShieldEvents.emit(mapOf("type" to "inbox", "sessionId" to sessionId,
            "key" to sbn.key, "packageName" to sbn.packageName, "sender" to sender.take(500), "text" to text.take(10000)))
    }
    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        // Even removals are session/expiry guarded. Clear queued content as well.
        val store = FocusShieldSessionStore(this)
        val active = store.current().active
        val cached = replies.remove(sbn.key)
        FocusShieldEvents.removeNotification(sbn.key)
        if (!active) { replies.clear(); return }
        if (cached != null) FocusShieldEvents.emit(mapOf("type" to "removed", "key" to sbn.key, "sessionId" to cached.sessionId))
    }
    override fun onListenerDisconnected() { listenerConnected = false; replies.clear(); super.onListenerDisconnected() }
    override fun onDestroy() {
        listenerConnected = false
        if (instance === this) instance = null
        replies.clear(); super.onDestroy()
    }

    companion object {
        @Volatile private var instance: FocusNotificationListenerService? = null

        /** Snoozes already-visible blocked notifications at session start. */
        fun snoozeActiveBlocked() {
            instance?.snoozeActiveBlockedInternal()
        }
        /** Releases snoozed notifications when a session ends early. */
        fun releaseSnoozed() {
            instance?.releaseSnoozedInternal()
        }
        private const val SNOOZED_KEYS = "snoozedNotificationKeys"
        private const val MAX_SNOOZED_KEYS = 200
        private data class CachedReply(val sessionId: String, val action: Notification.Action?, val capturedAt: Long)
        private val replies = BoundedMemoryCache<String, CachedReply>(100)
        private const val MAX_REPLY_AGE_MS = 5 * 60 * 1000L
        enum class ReplyResult { sent, stale, noReplyAction, failed }

        fun sendInlineReply(context: Context, key: String, text: String): ReplyResult {
            val store = FocusShieldSessionStore(context)
            if (!store.current().active) { replies.clear(); return ReplyResult.stale }
            val cached = replies.get(key) ?: return ReplyResult.stale
            if (cached.sessionId != store.snapshot()["sessionId"] || System.currentTimeMillis() - cached.capturedAt >= MAX_REPLY_AGE_MS) {
                replies.remove(key)
                FocusShieldEvents.removeNotification(key)
                return ReplyResult.stale
            }
            if (text.isBlank() || text.length > 10000) return ReplyResult.failed
            val action = cached.action ?: return ReplyResult.noReplyAction
            val pendingIntent = action.actionIntent ?: return ReplyResult.noReplyAction
            // Immutable actions discard fill-in reply data; activity actions can
            // open the distracting app. Neither is a supported inline reply.
            if (Build.VERSION.SDK_INT >= 31 && (pendingIntent.isImmutable || pendingIntent.isActivity)) return ReplyResult.noReplyAction
            val input = action.remoteInputs?.firstOrNull { it.allowFreeFormInput } ?: return ReplyResult.noReplyAction
            return try {
                val results = Bundle().apply { putCharSequence(input.resultKey, text) }
                val fillIn = Intent()
                RemoteInput.addResultsToIntent(arrayOf(input), fillIn, results)
                if (Build.VERSION.SDK_INT >= 28) RemoteInput.setResultsSource(fillIn, RemoteInput.SOURCE_FREE_FORM_INPUT)
                pendingIntent.send(context, 0, fillIn)
                ReplyResult.sent
            } catch (_: PendingIntent.CanceledException) {
                replies.remove(key)
                ReplyResult.stale
            } catch (_: Exception) { ReplyResult.failed }
        }
    }
}
