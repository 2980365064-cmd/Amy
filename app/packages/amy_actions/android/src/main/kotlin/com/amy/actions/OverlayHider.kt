package com.amy.actions

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

/**
 * 用别的 App 做事时（比如高德导航）先把悬浮窗藏起来，通知栏留一条状态；
 * 离开那个 App 或点通知时再把悬浮窗放回来。
 */
object OverlayHider {
    private const val CH = "amy_status"
    private const val NID = 7301
    @Volatile var watchPkg: String? = null
    @Volatile private var since = 0L

    /** 调悬浮窗插件的 OverlayService.setOverlayVisible（静态方法，两个插件不互相依赖，用反射） */
    private fun setVisible(v: Boolean): Boolean = try {
        Class.forName("flutter.overlay.window.flutter_overlay_window.OverlayService")
            .getMethod("setOverlayVisible", Boolean::class.javaPrimitiveType).invoke(null, v) as? Boolean ?: false
    } catch (e: Throwable) { false }

    fun hideWhile(ctx: Context, pkg: String, text: String) {
        if (!setVisible(false)) return // 悬浮窗没开
        watchPkg = pkg
        since = System.currentTimeMillis()
        val nm = ctx.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CH) == null)
            nm.createNotificationChannel(NotificationChannel(CH, "艾米状态", NotificationManager.IMPORTANCE_LOW))
        val pi = PendingIntent.getBroadcast(ctx, 0, Intent(ctx, Restore::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val n = (if (Build.VERSION.SDK_INT >= 26) android.app.Notification.Builder(ctx, CH) else android.app.Notification.Builder(ctx))
            .setSmallIcon(ctx.applicationInfo.icon)
            .setContentTitle(text)
            .setContentText("悬浮窗先收起来了，离开后自动回来；点这里立即显示")
            .setContentIntent(pi)
            .setOngoing(true)
            .build()
        try { nm.notify(NID, n) } catch (_: SecurityException) {}
    }

    fun restore(ctx: Context) {
        watchPkg = null
        setVisible(true)
        ctx.getSystemService(NotificationManager::class.java).cancel(NID)
    }

    /** 无障碍服务看到前台换了 App 时调用 */
    fun onForeground(ctx: Context, pkg: String) {
        val w = watchPkg ?: return
        if (System.currentTimeMillis() - since < 4000) return // 高德还在启动
        if (pkg == w || pkg in IGNORE || pkg.contains("inputmethod") || pkg.contains("secime")) return
        restore(ctx)
    }

    private val IGNORE = setOf("com.android.systemui", "com.vivo.upslide", "com.vivo.smartshot", "android")

    class Restore : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent?) = restore(c.applicationContext)
    }
}
