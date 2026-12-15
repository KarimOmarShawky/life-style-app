package com.example.lifestyle_mobile

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class FocusShieldBridge(private val activity: MainActivity, messenger: BinaryMessenger) {
    private val store = FocusShieldSessionStore(activity)
    private var notificationPermissionResult: MethodChannel.Result? = null
    private val methods = MethodChannel(messenger, CHANNEL)
    private val events = EventChannel(messenger, "$CHANNEL/events")
    init {
        events.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
                if ((arguments as? Map<*, *>)?.get("schemaVersion") != 1) {
                    sink.error("SCHEMA_VERSION", "Unsupported Focus Shield schema", null)
                    return
                }
                val snapshot = store.snapshot()
                FocusShieldEvents.attach(sink, snapshot["sessionId"] as String, snapshot["active"] as Boolean)
            }
            override fun onCancel(arguments: Any?) { FocusShieldEvents.detach() }
        })
        methods.setMethodCallHandler { call, result ->
            if (call.argument<Int>("schemaVersion") != 1) {
                result.error("SCHEMA_VERSION", "Unsupported Focus Shield schema", null)
                return@setMethodCallHandler
            }
            try {
                when (call.method) {
                    "getDetoxApps" -> result.success(ok() + ("apps" to detoxApps()))
                    "detoxStatus" -> result.success(detoxStatus(call.argument<String>("sessionId") ?: ""))
                    "startDetox" -> {
                        val id = requireNotNull(call.argument<String>("sessionId"))
                        require(id.startsWith("detox:"))
                        check(permissionStatus()["accessibility"] == true && FocusShieldAccessibilityService.isConnected())
                        val before = store.snapshot()
                        check(before["active"] != true || before["sessionId"] == id) { "Another shield owns the device" }
                        if (before["active"] != true) {
                            val apps = detoxApps().mapNotNull { it["packageName"] }.toSet()
                            val mode = call.argument<String>("mode")
                            require(mode == "strictFocus" || mode == "selectedApps")
                            val selected = if (mode == "strictFocus") apps else
                                (call.argument<List<String>>("packages") ?: emptyList()).toSet().intersect(apps)
                            require(selected.isNotEmpty()) { "No restrictable applications selected" }
                            store.start(id, "Digital Detox", requireNotNull(call.argument<Number>("endTimestampMs")).toLong(), selected)
                            FocusShieldAccessibilityService.refreshPackageFilter()
                            FocusShieldAccessibilityService.enforceForegroundNow()
                            FocusNotificationListenerService.snoozeActiveBlocked()
                        }
                        result.success(detoxStatus(id))
                    }
                    "stopDetox" -> {
                        val id = call.argument<String>("sessionId") ?: ""
                        val snapshot = store.snapshot()
                        if (id.startsWith("detox:") && snapshot["sessionId"] == id) store.stop("cancelled")
                        result.success(detoxStatus(id))
                    }
                    "clearOrphanDetox" -> {
                        val owner = store.snapshot()["sessionId"] as String
                        if (owner.startsWith("detox:")) store.stop("cancelled")
                        result.success(ok())
                    }
                    "getPermissionStatus" -> {
                        if (call.argument<Boolean>("requestNotifications") == true && Build.VERSION.SDK_INT >= 33 &&
                            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                            if (notificationPermissionResult != null) {
                                result.error("BUSY", "A permission request is already open", null)
                            } else {
                                notificationPermissionResult = result
                                activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
                            }
                        } else result.success(permissionStatus())
                    }
                    "openAccessibilitySettings" -> { activity.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)); result.success(ok()) }
                    "openNotificationListenerSettings" -> { activity.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)); result.success(ok()) }
                    "openBatteryOptimizationSettings" -> { activity.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)); result.success(ok()) }
                    "getShieldState" -> {
                        reconcileAccessibilityConnection()
                        result.success(store.snapshot())
                    }
                    "startShield" -> {
                        // A configured permission is not enough if Android has not
                        // connected the service (or has already disconnected it).
                        check(permissionStatus()["accessibility"] == true && FocusShieldAccessibilityService.isConnected()) {
                            "Accessibility service unavailable"
                        }
                        // Never trust the caller's list verbatim: keep only
                        // installed, non-safe packages (same rule as detox).
                        val installed = detoxApps().mapNotNull { it["packageName"] }.toSet()
                        val packages = (call.argument<List<String>>("blockedPackages")?.toSet() ?: emptySet())
                            .intersect(installed)
                        require(packages.isNotEmpty()) { "No blocked applications selected" }
                        store.start(requireNotNull(call.argument<String>("sessionId")), call.argument<String>("taskTitle") ?: "Focus",
                            requireNotNull(call.argument<Number>("endTimestampMs")).toLong(), packages)
                        FocusShieldAccessibilityService.refreshPackageFilter()
                        FocusShieldAccessibilityService.enforceForegroundNow()
                        FocusNotificationListenerService.snoozeActiveBlocked()
                        result.success(store.snapshot())
                    }
                    "stopShield" -> {
                        reconcileAccessibilityConnection()
                        // Session-bound when the caller names a session: a
                        // stale caller (e.g. account B's UI) cannot end
                        // account A's session. Sign-out passes no id and
                        // always stops (audit C-15).
                        val requestedSession = call.argument<String>("sessionId")
                        val currentSession = store.snapshot()["sessionId"] as String
                        if (!requestedSession.isNullOrEmpty() && requestedSession != currentSession) {
                            result.success(store.snapshot())
                            return@setMethodCallHandler
                        }
                        val requested = call.argument<String>("reason")
                        val reason = if (requested == "completed" || requested == "cancelled") requested else "manual"
                        store.stop(reason); result.success(store.snapshot())
                    }
                    "grantTemporaryBypass" -> {
                        val pkg = requireNotNull(call.argument<String>("packageName"))
                        val launch = requireNotNull(activity.packageManager.getLaunchIntentForPackage(pkg)) { "App cannot be opened" }
                        store.grantTemporaryBypass(pkg)
                        activity.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(store.snapshot())
                    }
                    "getInstalledApps" -> {
                        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                        val apps = activity.packageManager.queryIntentActivities(intent, 0)
                            .distinctBy { it.activityInfo.packageName }.map {
                                mapOf("packageName" to it.activityInfo.packageName,
                                    "label" to it.loadLabel(activity.packageManager).toString())
                            }.sortedBy { it["label"] }
                        result.success(ok() + ("apps" to apps))
                    }
                    // Both bridges retain schemaVersion 1.
                    "sendReply" -> result.success(ok() + ("result" to FocusNotificationListenerService.sendInlineReply(
                        activity, call.argument<String>("key") ?: "", call.argument<String>("text") ?: "").name))
                    "updateHomeWidget" -> {
                        LifeStyleAppWidgetProvider.saveDisplayData(activity, call.arguments as? Map<*, *> ?: emptyMap<Any, Any>())
                        result.success(ok())
                    }
                    else -> result.notImplemented()
                }
            } catch (error: IllegalArgumentException) {
                // Validation messages here are fixed internal strings (no
                // user content); surface them so the UI can show the real
                // reason, e.g. an empty blocked-app list.
                result.error("FOCUS_SHIELD_REJECTED", error.message ?: "Focus Shield request was rejected.", null)
            } catch (error: IllegalStateException) {
                result.error("FOCUS_SHIELD_REJECTED", error.message ?: "Focus Shield request was rejected.", null)
            } catch (_: Exception) {
                // Never include user content in error messages or logs.
                result.error("FOCUS_SHIELD_UNAVAILABLE", "Focus Shield action is unavailable. Check Android settings.", null)
            }
        }
    }
    private fun detoxApps(): List<Map<String, String>> {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val safe = store.safePackages()
        return activity.packageManager.queryIntentActivities(intent, 0)
            .distinctBy { it.activityInfo.packageName }
            .filter { it.activityInfo.packageName !in safe }
            .map { mapOf("packageName" to it.activityInfo.packageName,
                "label" to it.loadLabel(activity.packageManager).toString()) }
            .sortedBy { it["label"] }
    }
    private fun detoxStatus(id: String): Map<String, Any?> {
        reconcileAccessibilityConnection()
        val snapshot = store.snapshot()
        val owns = id.isNotEmpty() && snapshot["sessionId"] == id && snapshot["active"] == true
        val connected = permissionStatus()["accessibility"] == true && FocusShieldAccessibilityService.isConnected()
        val status = if (!owns) "off" else if (connected) "partial" else "unavailable"
        return ok() + mapOf("status" to status,
            "detail" to if (owns && connected)
                "Accessibility redirect configured for ${store.selectedPackages().size} apps. Settings, emergency apps and system controls stay available. Access can be revoked; this is not OS package suspension."
                else if (owns) "Accessibility is disconnected. Restrictions are not verified."
                else "No restriction owned by this Digital Detox session",
            "packages" to if (owns) store.selectedPackages().toList() else emptyList<String>())
    }
    private fun reconcileAccessibilityConnection() {
        val available = try {
            permissionStatus()["accessibility"] == true && FocusShieldAccessibilityService.isConnected()
        } catch (_: RuntimeException) {
            false // An unverifiable connection is not confirmed protection.
        }
        if (store.current().active && !available) store.stop("accessibility_lost")
    }
    fun onPermissionResult(requestCode: Int) {
        if (requestCode == REQUEST_NOTIFICATIONS) {
            notificationPermissionResult?.success(permissionStatus())
            notificationPermissionResult = null
        }
    }
    private fun permissionStatus(): Map<String, Any?> {
        fun enabled(setting: String, className: String): Boolean {
            val expected = ComponentName(activity, className)
            return Settings.Secure.getString(activity.contentResolver, setting)?.split(':')
                ?.any { ComponentName.unflattenFromString(it) == expected } == true
        }
        return ok() + mapOf(
            "accessibility" to enabled(Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, FocusShieldAccessibilityService::class.java.name),
            // The settings switch alone is not proof of enforcement: on
            // some OEM builds the service is enabled but never binds, and
            // sessions then own no restriction while appearing started.
            "accessibilityConnected" to FocusShieldAccessibilityService.isConnected(),
            "notificationListener" to enabled("enabled_notification_listeners", "com.example.lifestyle_mobile.FocusNotificationListenerService"),
            "notifications" to (Build.VERSION.SDK_INT < 33 || activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED),
        )
    }
    fun close() {
        notificationPermissionResult?.error("ACTIVITY_CLOSED", "Activity closed", null)
        notificationPermissionResult = null
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
        FocusShieldEvents.detach()
    }
    companion object {
        const val CHANNEL = "com.example.lifestyle_mobile/focus_shield"
        const val REQUEST_NOTIFICATIONS = 4403
        fun ok(): Map<String, Any?> = mapOf("schemaVersion" to 1)
    }
}
