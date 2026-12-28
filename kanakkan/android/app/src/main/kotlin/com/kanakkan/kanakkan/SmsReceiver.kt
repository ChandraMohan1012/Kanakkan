package com.kanakkan.kanakkan

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import io.flutter.plugin.common.EventChannel
import org.json.JSONArray
import org.json.JSONObject

class SmsReceiver : BroadcastReceiver() {

    companion object {
        @Volatile
        var eventSink: EventChannel.EventSink? = null

        private const val PREFS_NAME = "kanakkan_sms_buffer"
        private const val KEY_PENDING_SMS = "pending_sms_json"
        private val bufferLock = Any()

        fun getAndClearPendingSms(context: Context): List<Map<String, Any>> {
            synchronized(bufferLock) {
                val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val rawJson = prefs.getString(KEY_PENDING_SMS, "[]") ?: "[]"
                prefs.edit().remove(KEY_PENDING_SMS).commit()

                val list = mutableListOf<Map<String, Any>>()
                val array = JSONArray(rawJson)
                for (i in 0 until array.length()) {
                    val obj = array.getJSONObject(i)
                    list.add(
                        mapOf(
                            "sender" to obj.optString("sender", ""),
                            "body" to obj.optString("body", ""),
                            "timestamp" to obj.optLong("timestamp", System.currentTimeMillis())
                        )
                    )
                }
                return list
            }
        }

        private fun savePendingSms(
            context: Context,
            sender: String,
            body: String,
            timestamp: Long
        ) {
            synchronized(bufferLock) {
                val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val rawJson = prefs.getString(KEY_PENDING_SMS, "[]") ?: "[]"
                val array = JSONArray(rawJson)

                val obj = JSONObject().apply {
                    put("sender", sender)
                    put("body", body)
                    put("timestamp", timestamp)
                }
                array.put(obj)
                prefs.edit().putString(KEY_PENDING_SMS, array.toString()).commit()
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent)
        if (messages.isEmpty()) return

        // Group multi-part PDUs by sender so unrelated messages never merge.
        val grouped = linkedMapOf<String, Pair<StringBuilder, Long>>()
        for (msg in messages) {
            val sender = msg.originatingAddress ?: "UNKNOWN"
            val ts = msg.timestampMillis
            val entry = grouped.getOrPut(sender) { Pair(StringBuilder(), ts) }
            entry.first.append(msg.messageBody ?: "")
        }

        for ((sender, data) in grouped) {
            val body = data.first.toString()
            val timestamp = data.second
            val payload = mapOf(
                "captureStart" to context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .getLong("date_only_capture_start_ms", 0L),
                "sender" to sender,
                "body" to body,
                "timestamp" to timestamp
            )

            val sink = eventSink
            if (sink != null) {
                Handler(Looper.getMainLooper()).post {
                    sink.success(payload)
                }
            } else {
                savePendingSms(context, sender, body, timestamp)
            }
        }
    }
}
