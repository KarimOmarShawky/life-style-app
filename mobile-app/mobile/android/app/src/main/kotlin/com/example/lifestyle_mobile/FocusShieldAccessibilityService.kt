package com.example.lifestyle_mobile

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Context
import android.app.KeyguardManager
import android.content.SharedPreferences
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import java.util.Locale

class FocusShieldAccessibilityService : AccessibilityService() {
    private val engine = ShieldDecisionEngine()
    private val lastEvents = mutableMapOf<String, Long>()
    private var sessionId: String? = null
    private var foregroundPackage: String? = null
    private var blockOverlay: View? = null
    private var blockOverlaySessionId: String? = null
    private var blockOverlayPackage: String? = null
    private val overlayHandler = Handler(Looper.getMainLooper())
    private val dismissOverlayAtExpiry = Runnable {
        if (!currentState().active) dismissBlockOverlay()
    }

    // The event path used to rebuild the session store and re-read
    // SharedPreferences (plus a ContentResolver boot-count query) for
    // every window event in every app. The state is now cached and
    // invalidated by the preferences listener the moment anything
    // (start, stop, bypass, attempt) writes it, so the hot path is a
    // field read while expiry is still evaluated from the cached
    // monotonic elapsedEndMs on each event.
    private var cachedState: ShieldSessionState? = null
    @Volatile private var filterActive: Boolean? = null
    private val prefsListener =
        SharedPreferences.OnSharedPreferenceChangeListener { _, _ ->
            cachedState = null
            applyPackageFilter()
            val state = currentState()
            val currentId = FocusShieldSessionStore(this).snapshot()["sessionId"] as String
            if (!state.active || (blockOverlay != null && blockOverlaySessionId != currentId)) {
                dismissBlockOverlay()
            }
        }

    private fun currentState(): ShieldSessionState =
        cachedState ?: FocusShieldSessionStore(this).current().also {
            cachedState = it
        }

    private val recheckHandler = Handler(Looper.getMainLooper())
    private val recheck = object : Runnable {
        override fun run() {
            // Backstop: an already-foreground blocked app produces no new
            // window event, so re-enforce periodically during the session.
            val state = currentState()
            if (state.active) {
                // With canRetrieveWindowContent="false", rootInActiveWindow is
                // always null, so do not overwrite the event-tracked package.
                // applyPackageFilter() sets packageNames = null while active.
                applyPackageFilter()
                foregroundPackage?.let { enforcePackage(it) }
                recheckHandler.postDelayed(this, RECHECK_MS)
            } else {
                dismissBlockOverlay()
                applyPackageFilter()
            }
        }
    }
    private fun armRecheck() {
        recheckHandler.removeCallbacks(recheck)
        if (currentState().active) recheckHandler.postDelayed(recheck, RECHECK_MS)
    }

    override fun onServiceConnected() {
        instance = this
        getSharedPreferences("focus_shield_prefs", Context.MODE_PRIVATE)
            .registerOnSharedPreferenceChangeListener(prefsListener)
        // Rebind after reboot/process death: re-arm a surviving session,
        // clear an expired one, then enforce the current foreground app.
        FocusShieldSessionStore(this).rearmAfterBoot()
        filterActive = null
        applyPackageFilter()
        foregroundPackage?.let { enforcePackage(it) }
        armRecheck()
    }

    /** Immediate enforcement against whatever is foreground right now. */
    internal fun enforceForegroundNowInternal() {
        cachedState = null
        applyPackageFilter()
        foregroundPackage = rootInActiveWindow?.packageName?.toString()
            ?: foregroundPackage
        foregroundPackage?.let { enforcePackage(it) }
        armRecheck()
    }

    /**
     * Keeps canRetrieveWindowContent="false" (matching the Play Data Safety
     * declaration). Because rootInActiveWindow is always null with that flag,
     * listen to all package window-state changes (packageNames = null) while a
     * session is active so leaving to the launcher or an allowed app updates
     * foregroundPackage, and narrow back to this app alone when idle.
     */
    internal fun applyPackageFilter() {
        val active = currentState().active
        if (filterActive == active) return
        val info = serviceInfo ?: return
        info.packageNames = if (active) null else arrayOf(packageName)
        info.eventTypes = AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED
        info.feedbackType = AccessibilityServiceInfo.FEEDBACK_GENERIC
        info.notificationTimeout = 0
        serviceInfo = info
        filterActive = active
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        val state = currentState()
        if (event?.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            foregroundPackage = event.packageName?.toString()
        }
        if (!state.active) {
            dismissBlockOverlay()
            lastEvents.clear()
            recheckHandler.removeCallbacks(recheck)
            applyPackageFilter()
            return
        }
        if (foregroundPackage in engine.safePackagesForOverlay() || isKeyguardLocked()) {
            // Calls, emergency surfaces, system UI, settings, this app and
            // the lock screen must never sit underneath the block message.
            dismissBlockOverlay()
            return
        }
        armRecheck()
        if (event?.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        val packageName = foregroundPackage ?: return
        enforcePackage(packageName)
    }
    private fun enforcePackage(packageName: String) {
        val store = FocusShieldSessionStore(this)
        val state = currentState()
        val currentId = store.snapshot()["sessionId"] as String
        if (sessionId != currentId) {
            lastEvents.clear()
            sessionId = currentId
            applyPackageFilter()
        }
        val now = SystemClock.elapsedRealtime() // monotonic: wall-clock shifts cannot end the session
        if (blockOverlay != null && blockOverlaySessionId == currentId) {
            // The one overlay is already covering the blocked surface.
            // Periodic rechecks and split-screen events must not count the
            // same visible block as a new attempt every few seconds.
            if (engine.shouldBlock(packageName, now, state, null)) {
                blockOverlayPackage = packageName
            }
            return
        }
        if (!engine.shouldBlock(packageName, now, state, lastEvents[packageName])) {
            // Debounce counting, not safety: a rapid second launch must not
            // remain usable in a blocked app until another window event.
            if (engine.shouldBlock(packageName, now, state, null)) {
                if (!showBlockOverlay(packageName, currentId, state)) {
                    performGlobalAction(GLOBAL_ACTION_HOME)
                }
            }
            return
        }
        lastEvents[packageName] = now
        val snapshot = store.recordAttempt()
        val overlayShown = showBlockOverlay(packageName, currentId, state)
        FocusShieldEvents.emit(
            snapshot + mapOf(
                "type" to "intercept",
                "packageName" to packageName,
                "overlayShown" to overlayShown,
            )
        )
        if (!overlayShown) {
            // Fallback for old Android versions or a WindowManager failure:
            // leave the blocked app and let Flutter show its dialog.
            performGlobalAction(GLOBAL_ACTION_HOME)
            try {
                startActivity(FocusShieldSessionStore.focusIntent(this)
                    .putExtra("focusInterceptPackage", packageName))
            } catch (_: RuntimeException) { /* HOME already provided the safe exit. Never loop or crash. */ }
        }
    }

    private fun isKeyguardLocked(): Boolean = try {
        (getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager)?.isKeyguardLocked == true
    } catch (_: RuntimeException) {
        false
    }

    /**
     * Shows the block message from the Accessibility Service itself.
     *
     * TYPE_ACCESSIBILITY_OVERLAY is the window type reserved for an enabled
     * accessibility service, so this needs no SYSTEM_ALERT_WINDOW permission
     * and no "Display over other apps" step. Showing it here also removes
     * the old dependency on Flutter being alive, foregrounded and already on
     * FocusShieldScreen when the intercept event arrived.
     */
    private fun showBlockOverlay(
        packageName: String,
        currentSessionId: String,
        state: ShieldSessionState,
    ): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.LOLLIPOP_MR1) return false
        if (!state.active || isKeyguardLocked()) return false
        if (blockOverlay != null) {
            // Rapid repeats and split-screen window events update the one
            // existing window instead of stacking another message.
            blockOverlaySessionId = currentSessionId
            blockOverlayPackage = packageName
            scheduleOverlayExpiry(state)
            return true
        }

        val strings = blockStrings()
        val density = resources.displayMetrics.density
        fun dp(value: Int): Int = (value * density).toInt()

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(28), dp(28), dp(28), dp(24))
            background = GradientDrawable().apply {
                cornerRadius = dp(24).toFloat()
                setColor(Color.rgb(247, 243, 238))
            }
            addView(TextView(context).apply {
                text = strings.title
                textSize = 24f
                setTextColor(Color.rgb(45, 38, 32))
                gravity = Gravity.CENTER
                typeface = android.graphics.Typeface.DEFAULT_BOLD
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ))
            addView(TextView(context).apply {
                text = strings.body
                textSize = 16f
                setTextColor(Color.rgb(80, 70, 60))
                gravity = Gravity.CENTER
                setPadding(0, dp(14), 0, dp(22))
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ))
            addView(Button(context).apply {
                text = strings.back
                textSize = 16f
                isAllCaps = false
                contentDescription = strings.back
                setOnClickListener { returnToFocusFromOverlay() }
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(52),
            ))
        }
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(24), dp(24), dp(24), dp(24))
            setBackgroundColor(Color.argb(235, 24, 20, 17))
            contentDescription = strings.title
            isFocusable = true
            isFocusableInTouchMode = true
            setOnKeyListener { _, keyCode, _ ->
                // Hard friction: Back must not dismiss the message and reveal
                // the blocked app. The only action is Back to focus.
                keyCode == KeyEvent.KEYCODE_BACK || keyCode == KeyEvent.KEYCODE_MENU
            }
            addView(card, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ))
        }

        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.CENTER
        }

        return try {
            val manager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
            manager.addView(root, params)
            blockOverlay = root
            blockOverlaySessionId = currentSessionId
            blockOverlayPackage = packageName
            root.requestFocus()
            scheduleOverlayExpiry(state)
            true
        } catch (_: RuntimeException) {
            blockOverlay = null
            blockOverlaySessionId = null
            blockOverlayPackage = null
            false
        }
    }

    private fun scheduleOverlayExpiry(state: ShieldSessionState) {
        overlayHandler.removeCallbacks(dismissOverlayAtExpiry)
        val remaining = state.elapsedEndMs - SystemClock.elapsedRealtime()
        if (remaining > 0) {
            overlayHandler.postDelayed(dismissOverlayAtExpiry, remaining)
        } else {
            dismissBlockOverlay()
        }
    }

    private fun returnToFocusFromOverlay() {
        val interceptedPackage = blockOverlayPackage
        dismissBlockOverlay()
        performGlobalAction(GLOBAL_ACTION_HOME)
        try {
            startActivity(
                FocusShieldSessionStore.focusIntent(this)
                    .putExtra("focusInterceptPackage", interceptedPackage)
            )
        } catch (_: RuntimeException) {
            // HOME is the safe destination if the app cannot be foregrounded.
        }
    }

    private fun dismissBlockOverlay() {
        overlayHandler.removeCallbacks(dismissOverlayAtExpiry)
        val view = blockOverlay ?: run {
            blockOverlaySessionId = null
            blockOverlayPackage = null
            return
        }
        blockOverlay = null
        blockOverlaySessionId = null
        blockOverlayPackage = null
        try {
            (getSystemService(Context.WINDOW_SERVICE) as WindowManager).removeView(view)
        } catch (_: RuntimeException) {
            // The window may already be gone after unbind, reboot or an OEM
            // window-manager teardown. Never crash the enforcing service.
        }
    }

    private data class BlockStrings(val title: String, val body: String, val back: String)

    private fun blockStrings(): BlockStrings = when (Locale.getDefault().language) {
        "ar" -> BlockStrings(
            "انت في وقت التركيز",
            "الأبليكيشن ده مقفول لحد ما جلسة التركيز تخلص، وإشعارات الأبليكيشنز المقفولة مكتومة. لو عايز تنهي الجلسة، ادخل Dayshield والغيها من جوا.",
            "ارجع للتركيز",
        )
        "tr" -> BlockStrings(
            "Odaklanma zamanındasın",
            "Bu uygulama, odaklanma oturumun bitene kadar engellendi. Engellenen uygulamaların bildirimleri sessize alındı. Oturumu bitirmek için Dayshield'yı aç ve içeriden iptal et.",
            "Odaklanmaya dön",
        )
        "es" -> BlockStrings(
            "Estás en tiempo de concentración",
            "Esta aplicación está bloqueada hasta que termine tu sesión de concentración. Las notificaciones de las aplicaciones bloqueadas están silenciadas. Para terminar la sesión, abre Dayshield y cancélala desde dentro.",
            "Volver a concentrarte",
        )
        "de" -> BlockStrings(
            "Du bist in der Fokuszeit",
            "Diese App ist blockiert, bis deine Fokussitzung endet. Benachrichtigungen blockierter Apps sind stummgeschaltet. Um die Sitzung zu beenden, öffne Dayshield und brich sie dort ab.",
            "Zurück zum Fokus",
        )
        "fr" -> BlockStrings(
            "Vous êtes en période de concentration",
            "Cette application est bloquée jusqu'à la fin de votre session de concentration. Les notifications des applications bloquées sont mises en sourdine. Pour terminer la session, ouvrez Dayshield et annulez-la depuis l'intérieur.",
            "Retour à la concentration",
        )
        else -> BlockStrings(
            "You are in focus time",
            "This app is blocked until your focus session ends. Notifications from blocked apps are muted. To end the session, open Dayshield and cancel it from inside.",
            "Back to focus",
        )
    }

    override fun onInterrupt() { dismissBlockOverlay(); lastEvents.clear() }
    override fun onUnbind(intent: android.content.Intent?): Boolean {
        dismissBlockOverlay()
        recheckHandler.removeCallbacks(recheck)
        filterActive = null
        return super.onUnbind(intent)
    }
    override fun onDestroy() {
        dismissBlockOverlay()
        if (instance === this) {
            instance = null
            getSharedPreferences("focus_shield_prefs", Context.MODE_PRIVATE)
                .unregisterOnSharedPreferenceChangeListener(prefsListener)
            // Do not report continued protection after the enforcing service
            // disconnects. An old instance must never stop a newer connection.
            try { FocusShieldSessionStore(this).stop("accessibility_lost") }
            catch (_: RuntimeException) { /* Status reconciliation will retry. */ }
        }
        super.onDestroy()
    }
    companion object {
        fun isConnected(): Boolean = instance != null

        /** Re-applies the event package filter after a bridge-side start. */
        fun refreshPackageFilter() {
            instance?.applyPackageFilter()
        }

        /** Evicts an already-foreground blocked app at session start. */
        fun enforceForegroundNow() {
            instance?.enforceForegroundNowInternal()
        }

        private const val RECHECK_MS = 5000L

        // Deliberately a STRONG reference: the system keeps a bound
        // accessibility service alive through its binder, which does not
        // stop the garbage collector from clearing a weak reference to the
        // Java object. With a weak reference, isConnected() could report
        // false while the service was still bound and enforcing — and the
        // status reconciler then stopped live sessions seconds after they
        // started (seen on memory-aggressive OEM builds). The reference
        // is cleared in onDestroy, so this cannot leak a dead service.
        @Volatile
        private var instance: FocusShieldAccessibilityService? = null
        private val handler = Handler(Looper.getMainLooper())
        fun scheduleBypassRecheck(packageName: String, untilElapsedMs: Long) {
            handler.postDelayed({
                val service = instance
                if (service != null && service.foregroundPackage == packageName) {
                    val state = FocusShieldSessionStore(service).current()
                    if (state.tempBypassPackage == packageName && state.tempBypassUntilElapsedMs == untilElapsedMs) service.enforcePackage(packageName)
                }
            }, (untilElapsedMs - SystemClock.elapsedRealtime()).coerceAtLeast(0))
        }
    }
}
