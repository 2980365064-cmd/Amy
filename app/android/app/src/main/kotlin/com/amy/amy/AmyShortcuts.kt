package com.amy.amy

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.service.quicksettings.TileService

/** 通知栏开关和桌面小组件共用：录音状态 + 打开 amy://quick/<动作> 的 PendingIntent */
object AmyShortcuts {
    private const val PREFS = "amy_shortcuts"

    fun isRecording(ctx: Context) = ctx.getSharedPreferences(PREFS, 0).getBoolean("recording", false)

    fun setRecording(ctx: Context, on: Boolean) {
        ctx.getSharedPreferences(PREFS, 0).edit().putBoolean("recording", on).apply()
        TileService.requestListeningState(ctx, ComponentName(ctx, RecordTileService::class.java))
        val mgr = AppWidgetManager.getInstance(ctx)
        val ids = mgr.getAppWidgetIds(ComponentName(ctx, AmyWidget::class.java))
        if (ids.isNotEmpty()) AmyWidget.update(ctx, mgr, ids)
    }

    fun quickIntent(ctx: Context, action: String): Intent =
        Intent(Intent.ACTION_VIEW, Uri.parse("amy://quick/$action"), ctx, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)

    fun quickPending(ctx: Context, action: String, code: Int): PendingIntent =
        PendingIntent.getActivity(
            ctx, code, quickIntent(ctx, action),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
}
