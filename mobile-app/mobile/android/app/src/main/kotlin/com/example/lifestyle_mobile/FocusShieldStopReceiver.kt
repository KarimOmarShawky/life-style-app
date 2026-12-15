package com.example.lifestyle_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class FocusShieldStopReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val store = FocusShieldSessionStore(context)
        when (intent.action) {
            FocusShieldSessionStore.ACTION_EXPIRE -> store.current()
            FocusShieldSessionStore.ACTION_STOP -> store.stop("manual")
            // Every action declared in the manifest must re-arm, not just
            // BOOT_COMPLETED: package replacement and quick-boot variants
            // otherwise leave a surviving session without its alarm,
            // notification, or widget refresh.
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            "android.intent.action.QUICKBOOT_POWERON",
            "com.htc.intent.action.QUICKBOOT_POWERON" -> store.rearmAfterBoot()
        }
    }
}
