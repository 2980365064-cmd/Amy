package com.amy.amy

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.widget.RemoteViews

/** 桌面小组件：录会议（录音中变「停止录音」）、说一句、问 Claude、打开艾米 */
class AmyWidget : AppWidgetProvider() {
    override fun onUpdate(ctx: Context, mgr: AppWidgetManager, ids: IntArray) = update(ctx, mgr, ids)

    companion object {
        fun update(ctx: Context, mgr: AppWidgetManager, ids: IntArray) {
            val on = AmyShortcuts.isRecording(ctx)
            val v = RemoteViews(ctx.packageName, R.layout.amy_widget)
            v.setTextViewText(R.id.w_record, if (on) "■ 停止录音" else "● 录会议")
            v.setTextViewText(R.id.w_status, if (on) "艾米 · 正在录音" else "艾米")
            v.setOnClickPendingIntent(R.id.w_record, AmyShortcuts.quickPending(ctx, "record_toggle", 200))
            v.setOnClickPendingIntent(R.id.w_todo, AmyShortcuts.quickPending(ctx, "todo", 201))
            v.setOnClickPendingIntent(R.id.w_claude, AmyShortcuts.quickPending(ctx, "claude", 202))
            v.setOnClickPendingIntent(R.id.w_status, AmyShortcuts.quickPending(ctx, "home", 203))
            mgr.updateAppWidget(ids, v)
        }
    }
}
