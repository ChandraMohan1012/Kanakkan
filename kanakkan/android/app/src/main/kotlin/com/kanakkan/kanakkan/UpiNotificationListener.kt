package com.kanakkan.kanakkan

import android.app.Notification
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import io.flutter.plugin.common.EventChannel
import org.json.JSONArray
import org.json.JSONObject

class UpiNotificationListener : NotificationListenerService() {

    companion object {
        @Volatile
        var eventSink: EventChannel.EventSink? = null

        private const val PREFS_NAME = "kanakkan_upi_notif_buffer"
        private const val KEY_PENDING = "pending_notif_json"
        private const val KEY_LAST_BOUND_AT = "last_listener_bound_at"
        private val bufferLock = Any()

        private val supportedPackages = setOf(
            // UPI Apps
            "com.google.android.apps.nbu.paisa.user", // Google Pay
            "com.phonepe.app",                        // PhonePe
            "net.one97.paytm",                        // Paytm
            "in.org.npci.upiapp",                     // BHIM
            "com.dreamplug.androidapp",               // CRED
            // Indian Bank Apps
            "com.canarabank.mobility",                // Canara ai1
            "com.sbi.lotusintouch",                   // YONO SBI
            "com.sbi.SBIFreedomPlus",                 // YONO Lite SBI
            "com.snapwork.hdfc",                      // HDFC Bank
            "com.csam.icici.bank.imobile",            // ICICI iMobile Pay
            "com.axis.mobile",                        // Axis Mobile
            "com.msf.kbank.mobile",                   // Kotak Mobile Banking
            "com.kotak.bank.kmb",                     // Kotak811
            "com.IndianBank.IndOASIS",                // Indian Bank IndOASIS
            "com.iob.mobile",                         // IOB Mobile
            "com.bankofbaroda.mconnect",              // bob World
            "com.Version1"                            // PNB ONE
        )

        fun getAndClearPending(context: Context): List<Map<String, Any>> {
            synchronized(bufferLock) {
                val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val rawJson = prefs.getString(KEY_PENDING, "[]") ?: "[]"
                prefs.edit().remove(KEY_PENDING).commit()

                val list = mutableListOf<Map<String, Any>>()
                val array = JSONArray(rawJson)
                for (i in 0 until array.length()) {
                    val obj = array.getJSONObject(i)
                    list.add(
                        mapOf(
                            "packageName" to obj.optString("packageName", ""),
                            "title" to obj.optString("title", ""),
                            "text" to obj.optString("text", ""),
                            "timestamp" to obj.optLong("timestamp", System.currentTimeMillis())
                        )
                    )
                }
                return list
            }
        }

        fun getLastListenerBoundAt(context: Context): Long {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            return prefs.getLong(KEY_LAST_BOUND_AT, 0L)
        }

        private fun savePending(
            context: Context,
            packageName: String,
            title: String,
            text: String,
            timestamp: Long
        ) {
            synchronized(bufferLock) {
                val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val rawJson = prefs.getString(KEY_PENDING, "[]") ?: "[]"
                val array = JSONArray(rawJson)

                val obj = JSONObject().apply {
                    put("packageName", packageName)
                    put("title", title)
                    put("text", text)
                    put("timestamp", timestamp)
                }
                array.put(obj)
                prefs.edit().putString(KEY_PENDING, array.toString()).commit()
            }
        }
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        val prefs = applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit().putLong(KEY_LAST_BOUND_AT, System.currentTimeMillis()).apply()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        val pkg = sbn.packageName ?: return
        if (!supportedPackages.contains(pkg)) return

        if ((sbn.notification.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return
        val extras = sbn.notification?.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()
            ?: extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()
            ?: ""
        if (title.isBlank() && text.isBlank()) return

        val timestamp = sbn.postTime
        val payload = mapOf(
            "packageName" to pkg,
            "title" to title,
            "text" to text,
            "timestamp" to timestamp
        )

        val sink = eventSink
        if (sink != null) {
            Handler(Looper.getMainLooper()).post {
                sink.success(payload)
            }
        } else {
            savePending(applicationContext, pkg, title, text, timestamp)
        }
    }
}
