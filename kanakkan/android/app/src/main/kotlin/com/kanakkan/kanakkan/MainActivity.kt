package com.kanakkan.kanakkan

import android.Manifest
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import android.view.WindowManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {
    // Some devices persist an SMS without delivering its live broadcast.
    // Notify Dart only that the inbox changed. Use the existing permission-
    // checked scanner and ledger deduplication for the actual messages.
    private val inboxHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var observingInbox = false
    private val refreshInbox = Runnable {
        if (observingInbox && hasSmsPermissions()) {
            SmsReceiver.eventSink?.success(mapOf("inboxChanged" to true))
        }
    }
    private val inboxObserver = object : android.database.ContentObserver(inboxHandler) {
        override fun onChange(selfChange: Boolean) {
            inboxHandler.removeCallbacks(refreshInbox)
            inboxHandler.postDelayed(refreshInbox, 900L)
        }
    }
    private fun observeInbox() {
        if (observingInbox || !hasSmsPermissions() || SmsReceiver.eventSink == null) return
        try {
            contentResolver.registerContentObserver(
                android.provider.Telephony.Sms.CONTENT_URI, true, inboxObserver
            )
            observingInbox = true
        } catch (_: SecurityException) {
            // Permission can change between checking and registering.
        }
    }
    private fun stopObservingInbox() {
        inboxHandler.removeCallbacks(refreshInbox)
        if (observingInbox) contentResolver.unregisterContentObserver(inboxObserver)
        observingInbox = false
    }

    private val hideNavBarsRunnable = Runnable {
        applyImmersiveNavigation()
    }

    private fun applyImmersiveNavigation() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.let { controller ->
                controller.systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                controller.hide(WindowInsets.Type.navigationBars())
            }
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = (
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            )
        }
    }

    override fun onResume() {
        super.onResume()
        observeInbox()
        window.decorView.post { applyImmersiveNavigation() }
    }

    override fun onPostResume() {
        super.onPostResume()
        window.decorView.post { applyImmersiveNavigation() }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) window.decorView.post { applyImmersiveNavigation() }
    }

    override fun onPause() {
        stopObservingInbox()
        super.onPause()
    }

    private var lockChannel: MethodChannel? = null
    private val screenReceiver = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: android.content.Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SCREEN_OFF) {
                lockChannel?.invokeMethod("screenOff", null)
            }
        }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        applyImmersiveNavigation()
        ViewCompat.setOnApplyWindowInsetsListener(window.decorView) { view, insets ->
            if (insets.isVisible(WindowInsetsCompat.Type.navigationBars()) &&
                !insets.isVisible(WindowInsetsCompat.Type.ime())
            ) {
                inboxHandler.removeCallbacks(hideNavBarsRunnable)
                inboxHandler.postDelayed(hideNavBarsRunnable, 2500L)
            }
            ViewCompat.onApplyWindowInsets(view, insets)
        }
        ContextCompat.registerReceiver(
            this, screenReceiver, android.content.IntentFilter(Intent.ACTION_SCREEN_OFF),
            ContextCompat.RECEIVER_NOT_EXPORTED
        )
    }
    companion object {
        private const val METHOD_CHANNEL = "com.kanakkan/sms_methods"
        private const val EVENT_CHANNEL = "com.kanakkan/sms_stream"
        private const val UPI_NOTIF_EVENT_CHANNEL = "com.kanakkan/upi_notif_stream"
        private const val SMS_PERMISSION_REQUEST_CODE = 1001
    }

    private var pendingPermissionResult: MethodChannel.Result? = null
    private val ioExecutor = Executors.newSingleThreadExecutor()

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Persist once across restarts. Never backfill the entire historic inbox.
        val prefs = getSharedPreferences("kanakkan_sms_buffer", android.content.Context.MODE_PRIVATE)
        val startKey = "date_only_capture_start_ms"
        val captureStart = prefs.getLong(startKey, 0L).takeIf { it > 0L }
            ?: System.currentTimeMillis().also { prefs.edit().putLong(startKey, it).apply() }
        lockChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.kanakkan/screen_lock")

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "checkPermissions" -> {
                        result.success(hasSmsPermissions())
                    }
                    "requestPermissions" -> {
                        if (hasSmsPermissions()) {
                            result.success(true)
                        } else {
                            pendingPermissionResult?.error(
                                "CANCELLED",
                                "Superseded by a new permission request",
                                null
                            )
                            pendingPermissionResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(
                                    Manifest.permission.READ_SMS,
                                    Manifest.permission.RECEIVE_SMS
                                ),
                                SMS_PERMISSION_REQUEST_CODE
                            )
                        }
                    }
                    "scanInbox" -> {
                        if (!hasSmsPermissions()) {
                            result.success(emptyList<Map<String, Any>>())
                        } else {
                            val limit = call.argument<Int>("limit") ?: 200
                            val daysBack = call.argument<Int>("daysBack") ?: 60
                            ioExecutor.execute {
                                val messages = SmsInboxScanner.scanInbox(
                                    applicationContext,
                                    limit,
                                    daysBack
                                )
                                val batch = messages.map { it + ("captureStart" to captureStart) }
                                runOnUiThread { result.success(batch) }
                            }
                        }
                    }
                    "checkNotificationAccess" -> {
                        result.success(isNotificationServiceEnabled())
                    }
                    "openNotificationSettings" -> {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        result.success(true)
                    }
                    "getCaptureHealthNative" -> {
                        result.success(
                            mapOf(
                                "notifAccess" to isNotificationServiceEnabled(),
                                "lastListenerBoundAt" to UpiNotificationListener.getLastListenerBoundAt(
                                    applicationContext
                                )
                            )
                        )
                    }
                    "updateHomeWidget" -> {
                        val totalText = call.argument<String>("totalText") ?: "₹0"
                        val cashText = call.argument<String>("cashText") ?: "₹0"
                        val bankText = call.argument<String>("bankText") ?: "₹0"
                        KanakkanWidgetProvider.updateBalances(
                            applicationContext,
                            totalText,
                            cashText,
                            bankText
                        )
                        result.success(true)
                    }
                    "consumeQuickSpendLaunch" -> {
                        val shouldOpen = intent?.getBooleanExtra(
                            KanakkanWidgetProvider.EXTRA_OPEN_QUICK_SPEND,
                            false
                        ) ?: false
                        if (shouldOpen) {
                            intent?.removeExtra(KanakkanWidgetProvider.EXTRA_OPEN_QUICK_SPEND)
                        }
                        result.success(shouldOpen)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    SmsReceiver.eventSink = events
                    observeInbox()
                    val buffered = SmsReceiver.getAndClearPendingSms(applicationContext)
                    for (sms in buffered) {
                        events?.success(sms + ("captureStart" to captureStart))
                    }
                }

                override fun onCancel(arguments: Any?) {
                    stopObservingInbox()
                    SmsReceiver.eventSink = null
                }
            })

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, UPI_NOTIF_EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    UpiNotificationListener.eventSink = events
                    val buffered = UpiNotificationListener.getAndClearPending(applicationContext)
                    for (item in buffered) {
                        events?.success(item)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    UpiNotificationListener.eventSink = null
                }
            })
    }

    private fun isNotificationServiceEnabled(): Boolean {
        val flat = Settings.Secure.getString(contentResolver, "enabled_notification_listeners")
            ?: return false
        val expected = ComponentName(this, UpiNotificationListener::class.java).flattenToString()
        return flat.split(":").any { it.equals(expected, ignoreCase = true) }
    }

    private fun hasSmsPermissions(): Boolean {
        val readGranted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.READ_SMS
        ) == PackageManager.PERMISSION_GRANTED
        val receiveGranted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECEIVE_SMS
        ) == PackageManager.PERMISSION_GRANTED
        return readGranted && receiveGranted
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == SMS_PERMISSION_REQUEST_CODE) {
            val granted = grantResults.isNotEmpty() &&
                grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            if (granted) observeInbox()
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        }
    }

    override fun onDestroy() {
        stopObservingInbox()
        SmsReceiver.eventSink = null
        UpiNotificationListener.eventSink = null
        ioExecutor.shutdown()
        unregisterReceiver(screenReceiver)
        lockChannel = null
        super.onDestroy()
    }
}
