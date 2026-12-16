package com.kanakkan.kanakkan

import android.content.Context
import android.provider.Telephony

object SmsInboxScanner {

    /// Queries recent inbox SMS and returns them in chronological order (oldest-first)
    /// so running balances and reconciliation are computed accurately.
    fun scanInbox(context: Context, limit: Int = 200, daysBack: Int = 60): List<Map<String, Any>> {
        val result = mutableListOf<Map<String, Any>>()
        val cutoffMillis = System.currentTimeMillis() - (daysBack.toLong() * 24L * 60L * 60L * 1000L)

        val projection = arrayOf(
            Telephony.Sms.ADDRESS,
            Telephony.Sms.BODY,
            Telephony.Sms.DATE
        )
        val selection = "${Telephony.Sms.DATE} >= ?"
        val selectionArgs = arrayOf(cutoffMillis.toString())
        val sortOrder = "${Telephony.Sms.DATE} DESC"

        try {
            val cursor = context.contentResolver.query(
                Telephony.Sms.Inbox.CONTENT_URI,
                projection,
                selection,
                selectionArgs,
                sortOrder
            )

            cursor?.use {
                val addressIdx = it.getColumnIndexOrThrow(Telephony.Sms.ADDRESS)
                val bodyIdx = it.getColumnIndexOrThrow(Telephony.Sms.BODY)
                val dateIdx = it.getColumnIndexOrThrow(Telephony.Sms.DATE)

                while (it.moveToNext() && result.size < limit) {
                    val sender = it.getString(addressIdx) ?: ""
                    val body = it.getString(bodyIdx) ?: ""
                    val timestamp = it.getLong(dateIdx)
                    result.add(
                        mapOf(
                            "sender" to sender,
                            "body" to body,
                            "timestamp" to timestamp
                        )
                    )
                }
            }
        } catch (_: Exception) {
            return emptyList()
        }

        return result.reversed()
    }
}
