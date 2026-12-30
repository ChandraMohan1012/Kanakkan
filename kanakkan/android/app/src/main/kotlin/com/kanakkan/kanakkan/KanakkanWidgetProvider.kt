package com.kanakkan.kanakkan

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews

class KanakkanWidgetProvider : AppWidgetProvider() {

    companion object {
        const val ACTION_TOGGLE_MASK = "com.kanakkan.kanakkan.ACTION_TOGGLE_MASK"
        const val EXTRA_OPEN_QUICK_SPEND = "open_quick_spend"
        private const val PREFS = "kanakkan_widget_prefs"
        private const val KEY_TOTAL = "total_text"
        private const val KEY_CASH = "cash_text"
        private const val KEY_BANK = "bank_text"
        private const val KEY_MASKED = "is_masked"

        fun updateBalances(
            context: Context,
            totalText: String,
            cashText: String,
            bankText: String,
        ) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            prefs.edit()
                .putString(KEY_TOTAL, totalText)
                .putString(KEY_CASH, cashText)
                .putString(KEY_BANK, bankText)
                .apply()
            refreshAllWidgets(context)
        }

        fun refreshAllWidgets(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(
                ComponentName(context, KanakkanWidgetProvider::class.java)
            )
            for (id in ids) {
                updateSingleWidget(context, manager, id)
            }
        }

        private fun updateSingleWidget(
            context: Context,
            manager: AppWidgetManager,
            widgetId: Int,
        ) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val isMasked = prefs.getBoolean(KEY_MASKED, true)
            val totalText = prefs.getString(KEY_TOTAL, "₹0") ?: "₹0"
            val cashText = prefs.getString(KEY_CASH, "₹0") ?: "₹0"
            val bankText = prefs.getString(KEY_BANK, "₹0") ?: "₹0"

            val views = RemoteViews(context.packageName, R.layout.kanakkan_home_widget)
            if (isMasked) {
                views.setTextViewText(R.id.tv_total_balance, "₹ XXXX")
                views.setTextViewText(R.id.tv_cash_balance, "Cash: ₹ XXX")
                views.setTextViewText(R.id.tv_bank_balance, "Bank: ₹ XXXX")
                views.setImageViewResource(R.id.btn_toggle_eye, R.drawable.ic_widget_eye_off)
            } else {
                views.setTextViewText(R.id.tv_total_balance, totalText)
                views.setTextViewText(R.id.tv_cash_balance, "Cash: $cashText")
                views.setTextViewText(R.id.tv_bank_balance, "Bank: $bankText")
                views.setImageViewResource(R.id.btn_toggle_eye, R.drawable.ic_widget_eye)
            }

            val toggleIntent = Intent(context, KanakkanWidgetProvider::class.java).apply {
                action = ACTION_TOGGLE_MASK
            }
            val togglePending = PendingIntent.getBroadcast(
                context,
                101,
                toggleIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(R.id.btn_toggle_eye, togglePending)

            val quickAddIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(EXTRA_OPEN_QUICK_SPEND, true)
            }
            val quickAddPending = PendingIntent.getActivity(
                context,
                102,
                quickAddIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(R.id.btn_quick_add, quickAddPending)

            val openAppIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val openAppPending = PendingIntent.getActivity(
                context,
                103,
                openAppIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(R.id.widget_root, openAppPending)

            manager.updateAppWidget(widgetId, views)
        }
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        for (id in appWidgetIds) {
            updateSingleWidget(context, appWidgetManager, id)
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        if (intent.action == ACTION_TOGGLE_MASK) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val current = prefs.getBoolean(KEY_MASKED, true)
            prefs.edit().putBoolean(KEY_MASKED, !current).apply()
            refreshAllWidgets(context)
        }
    }
}
