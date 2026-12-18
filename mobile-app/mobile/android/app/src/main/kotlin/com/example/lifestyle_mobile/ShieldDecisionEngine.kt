package com.example.lifestyle_mobile

/** Pure policy: no Android objects, clocks, preferences or side effects. */
data class ShieldSessionState(
    val active: Boolean = false,
    /** Display end, rebased onto the current wall clock by the store. */
    val endTimestampMs: Long = 0,
    /** Monotonic (elapsedRealtime) end; the enforcement authority in-boot. */
    val elapsedEndMs: Long = 0,
    val blockedPackages: Set<String> = emptySet(),
    val allowlistedPackages: Set<String> = emptySet(),
    val tempBypassPackage: String? = null,
    val tempBypassUntilMs: Long = 0,
    val tempBypassUntilElapsedMs: Long = 0,
)

enum class ShieldClockDecision { ACTIVE, EXPIRED, REBASE_AFTER_REBOOT }

data class ShieldClockResolution(val decision: ShieldClockDecision, val remainingMs: Long)

class ShieldDecisionEngine {
    /**
     * [nowMs] is elapsedRealtime (monotonic), never wall clock: shifting the
     * device clock must neither end nor extend a session (audit C-01).
     * [lastEventMs] is likewise an elapsedRealtime reading.
     */
    fun shouldBlock(packageName: String, nowMs: Long, sessionState: ShieldSessionState, lastEventMs: Long?): Boolean {
        if (!sessionState.active || nowMs >= sessionState.elapsedEndMs) return false
        if (packageName in SAFE_PACKAGES || packageName in sessionState.allowlistedPackages) return false
        if (packageName == sessionState.tempBypassPackage && nowMs < sessionState.tempBypassUntilElapsedMs) return false
        if (packageName !in sessionState.blockedPackages) return false
        if (lastEventMs != null && nowMs - lastEventMs in 0 until DEBOUNCE_MS) return false
        return true
    }

    fun safePackagesForOverlay(): Set<String> = SAFE_PACKAGES

    companion object {
        const val DEBOUNCE_MS = 1500L
        /** Persisted session survives reboot iff its end is still ahead. */
        fun survivesReboot(endTimestampMs: Long, nowMs: Long): Boolean =
            endTimestampMs > nowMs

        /**
         * Clock policy (audit C-01). Within one boot the monotonic
         * elapsedRealtime anchor is the only authority: wall-clock jumps of
         * any size or direction neither expire nor extend the session.
         * elapsedRealtime resets on reboot, so across a reboot the persisted
         * wall-clock end plus the boot count are the only evidence left; the
         * remaining time is then capped at the original session duration so
         * a clock set backwards before reboot cannot extend it. Residual:
         * a clock set forwards past the end and then rebooted is
         * indistinguishable from the phone being off past the end, and
         * expires the session.
         */
        fun resolveClock(
            sameBoot: Boolean,
            elapsedNowMs: Long,
            elapsedEndMs: Long,
            wallNowMs: Long,
            wallEndMs: Long,
            durationMs: Long,
        ): ShieldClockResolution {
            if (sameBoot) {
                val remaining = elapsedEndMs - elapsedNowMs
                return if (remaining > 0) ShieldClockResolution(ShieldClockDecision.ACTIVE, remaining)
                else ShieldClockResolution(ShieldClockDecision.EXPIRED, 0)
            }
            var remaining = wallEndMs - wallNowMs
            if (durationMs > 0) remaining = minOf(remaining, durationMs)
            return if (remaining > 0) ShieldClockResolution(ShieldClockDecision.REBASE_AFTER_REBOOT, remaining)
            else ShieldClockResolution(ShieldClockDecision.EXPIRED, 0)
        }
        val SAFE_PACKAGES = setOf(
            "com.example.lifestyle_mobile", "com.lifestyle.app", "com.android.systemui", "com.android.settings",
            "com.android.phone", "com.android.server.telecom", "com.android.dialer", "com.google.android.dialer",
            "com.samsung.android.dialer", "com.samsung.android.incallui", "com.android.incallui",
            "com.android.emergency", "com.google.android.apps.safetyhub", "com.samsung.android.app.telephonyui",
            "com.google.android.permissioncontroller", "com.android.permissioncontroller",
            "com.google.android.packageinstaller", "com.android.packageinstaller",
        )
    }
}
