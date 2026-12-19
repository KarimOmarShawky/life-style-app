package com.example.lifestyle_mobile

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest

/**
 * FLAG_SECURE toggling and sensitive clipboard copies (audit C-03/C-04).
 *
 * FLAG_SECURE is applied only while a sensitive surface is on screen
 * (auth, password/OTP, account export/archive, focus inbox): screenshots,
 * recording, casting and recents thumbnails are blocked there, while the
 * rest of the app stays screenshot-able for normal sharing. Dart keeps a
 * refcount and sends the resulting boolean.
 *
 * Clipboard copies are marked sensitive on Android 13+ (hidden from the
 * clipboard preview/history UI) and auto-cleared after a caller-chosen
 * delay, but only if the clipboard still holds our exact clip.
 */
class WindowSecurityBridge(private val activity: MainActivity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val handler = Handler(Looper.getMainLooper())
    private var clearRunnable: Runnable? = null

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "setSecure" -> {
                        val secure = call.argument<Boolean>("secure") ?: false
                        if (secure) {
                            activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                        result.success(null)
                    }
                    "copySensitive" -> {
                        val text = call.argument<String>("text")
                        val clearAfterMs = (call.argument<Number>("clearAfterMs")?.toLong() ?: 120_000L)
                            .coerceIn(5_000L, 900_000L)
                        if (text.isNullOrEmpty()) {
                            result.success(false)
                        } else {
                            copySensitive(text, clearAfterMs)
                            result.success(true)
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                // Never echo clipboard content in errors.
                result.error("WINDOW_SECURITY_UNAVAILABLE", "Window security action unavailable", null)
            }
        }
    }

    private fun copySensitive(text: String, clearAfterMs: Long) {
        val clipboard = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = ClipData.newPlainText("Dayshield", text)
        if (Build.VERSION.SDK_INT >= 33) {
            clip.description.extras = PersistableBundle().apply {
                putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
            }
        }
        clipboard.setPrimaryClip(clip)
        // Retain only a hash for the timed-clear comparison, not the text.
        val expectedHash = hash(text)
        clearRunnable?.let(handler::removeCallbacks)
        val runnable = Runnable {
            try {
                val current = clipboard.primaryClip
                val currentText = if (current != null && current.itemCount > 0) {
                    current.getItemAt(0).coerceToText(activity)?.toString()
                } else null
                if (currentText != null && hash(currentText) == expectedHash) {
                    if (Build.VERSION.SDK_INT >= 28) {
                        clipboard.clearPrimaryClip()
                    } else {
                        clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
                    }
                }
            } catch (_: Exception) {
                // Best effort: the sensitive flag still hides the preview.
            }
        }
        clearRunnable = runnable
        handler.postDelayed(runnable, clearAfterMs)
    }

    private fun hash(value: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(value.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }

    fun close() {
        clearRunnable?.let(handler::removeCallbacks)
        channel.setMethodCallHandler(null)
    }

    companion object {
        const val CHANNEL = "com.example.lifestyle_mobile/window_security"
    }
}
