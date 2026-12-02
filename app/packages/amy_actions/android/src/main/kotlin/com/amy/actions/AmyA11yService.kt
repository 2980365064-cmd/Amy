package com.amy.actions

import android.accessibilityservice.AccessibilityService
import android.graphics.Bitmap
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import java.io.File

/** 截屏；另外只在高德地图里、艾米刚发起导航后的 40 秒内，帮你点“开始导航”。其他 App 的内容一概不读。 */
class AmyA11yService : AccessibilityService() {
    companion object {
        @Volatile var instance: AmyA11yService? = null
        /** 艾米发起导航的截止时间：这之前在高德里看到“开始导航”就点一下 */
        @Volatile var autoNaviUntil = 0L
    }

    override fun onServiceConnected() { instance = this }
    override fun onUnbind(intent: android.content.Intent?): Boolean { instance = null; return super.onUnbind(intent) }
    override fun onDestroy() { instance = null; super.onDestroy() }
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event?.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED && OverlayHider.watchPkg != null)
            event.packageName?.toString()?.let { OverlayHider.onForeground(this, it) }
    }

    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private var pickedCandidate = false

    /** 艾米刚让高德打开路线：40 秒内每 0.7 秒看一眼高德，见到候选列表点第一个，见到“开始导航”点它 */
    private var lastDbg = ""
    private fun dbg(m: String) { if (m != lastDbg) { lastDbg = m; android.widget.Toast.makeText(this, m, android.widget.Toast.LENGTH_SHORT).show() } }

    private var lastTap = 0L

    fun armNavi() {
        if (System.currentTimeMillis() - lastTap < 30_000) return  // 刚点过，别再点（会把导航退掉）
        autoNaviUntil = System.currentTimeMillis() + 40_000
        pickedCandidate = false
        handler.removeCallbacksAndMessages(null)
        handler.postDelayed(::naviTick, 1500)
    }

    private fun naviTick() {
        if (System.currentTimeMillis() > autoNaviUntil) return
        if (stepNavi()) { autoNaviUntil = 0L; lastTap = System.currentTimeMillis(); handler.removeCallbacksAndMessages(null); return }
        handler.postDelayed(::naviTick, 700)
    }

    /** 返回 true 表示已点了“开始导航” */
    private fun stepNavi(): Boolean {
        val all = windows.mapNotNull { it.root } + listOfNotNull(rootInActiveWindow)
        val roots = all.filter { it.packageName == "com.autonavi.minimap" }
        val btns = roots.flatMap { findByLabel(it, "开始导航") }
        btns.firstOrNull()?.let { tap(it); return true }
        for (root in roots) {
            if (!pickedCandidate && root.findAccessibilityNodeInfosByText("输入终点").any { it.isVisibleToUser }) {
                val list = findScrollable(root) ?: continue
                for (i in 0 until list.childCount) {
                    val item = list.getChild(i) ?: continue
                    if (item.isVisibleToUser && item.boundsHeight() > 60) { tap(item); pickedCandidate = true; return false }
                }
            }
            val btn = root.findAccessibilityNodeInfosByText("开始导航")
                .firstOrNull { it.text?.toString() == "开始导航" && it.isVisibleToUser } ?: continue
            dbg("点开始导航")
            tap(btn)
            return true
        }
        return false
    }

    private fun tap(n: android.view.accessibility.AccessibilityNodeInfo) {
        val r = android.graphics.Rect(); n.getBoundsInScreen(r)
        val path = android.graphics.Path().apply { moveTo(r.exactCenterX(), r.exactCenterY()) }
        dispatchGesture(android.accessibilityservice.GestureDescription.Builder()
            .addStroke(android.accessibilityservice.GestureDescription.StrokeDescription(path, 0, 60)).build(), null, null)
    }

    override fun onInterrupt() {}

    private fun android.view.accessibility.AccessibilityNodeInfo.boundsHeight(): Int {
        val r = android.graphics.Rect(); getBoundsInScreen(r); return r.height()
    }

    private fun findByLabel(n: android.view.accessibility.AccessibilityNodeInfo, label: String,
                            out: MutableList<android.view.accessibility.AccessibilityNodeInfo> = mutableListOf()): List<android.view.accessibility.AccessibilityNodeInfo> {
        val t = n.text?.toString() ?: n.contentDescription?.toString()
        if (t?.trim() == label) {
            val r = android.graphics.Rect(); n.getBoundsInScreen(r)
            if (r.width() > 0 && r.height() > 0) out.add(n)
        }
        for (i in 0 until n.childCount) n.getChild(i)?.let { findByLabel(it, label, out) }
        return out
    }

    private fun findScrollable(n: android.view.accessibility.AccessibilityNodeInfo): android.view.accessibility.AccessibilityNodeInfo? {
        if (n.isScrollable && n.isVisibleToUser) return n
        for (i in 0 until n.childCount) n.getChild(i)?.let { c -> findScrollable(c)?.let { return it } }
        return null
    }

    /** 截当前屏幕，压到宽 1080 以内存成 JPEG（缓存目录），回调文件路径或错误 */
    fun capture(out: File, done: (String?, String?) -> Unit) {
        if (android.os.Build.VERSION.SDK_INT < 30) return done(null, "系统版本太低，不支持自动截屏")
        takeScreenshot(Display.DEFAULT_DISPLAY, mainExecutor, object : TakeScreenshotCallback {
            override fun onSuccess(r: ScreenshotResult) {
                try {
                    val hw = Bitmap.wrapHardwareBuffer(r.hardwareBuffer, r.colorSpace)
                        ?: return done(null, "截图读不出来")
                    var bmp = hw.copy(Bitmap.Config.ARGB_8888, false)
                    hw.recycle(); r.hardwareBuffer.close()
                    if (bmp.width > 1080) {
                        val s = Bitmap.createScaledBitmap(bmp, 1080, bmp.height * 1080 / bmp.width, true)
                        bmp.recycle(); bmp = s
                    }
                    out.outputStream().use { bmp.compress(Bitmap.CompressFormat.JPEG, 85, it) }
                    bmp.recycle()
                    done(out.absolutePath, null)
                } catch (e: Exception) { done(null, e.message) }
            }
            override fun onFailure(code: Int) { done(null, "截屏失败（错误码 $code），稍等一秒再试") }
        })
    }
}
