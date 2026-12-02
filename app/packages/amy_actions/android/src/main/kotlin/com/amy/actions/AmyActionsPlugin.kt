package com.amy.actions

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.net.Uri
import android.provider.AlarmClock
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

/** 不依赖前台 Activity：悬浮窗引擎里也能用（悬浮窗可见时系统允许从后台启动界面）。 */
class AmyActionsPlugin : FlutterPlugin {
    private var channel: MethodChannel? = null
    private lateinit var ctx: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        ctx = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "amy/actions").also {
            it.setMethodCallHandler { call, result ->
                if (call.method == "capture") {
                    val svc = AmyA11yService.instance
                    if (svc == null) { result.error("NEED_A11Y", "还没开启艾米的无障碍权限", null); return@setMethodCallHandler }
                    val f = java.io.File(ctx.cacheDir, "look_${System.currentTimeMillis()}.jpg")
                    svc.capture(f) { path, err -> if (path != null) result.success(path) else result.error("capture", err, null) }
                    return@setMethodCallHandler
                }
                if (call.method == "a11yEnabled") { result.success(AmyA11yService.instance != null); return@setMethodCallHandler }
                if (call.method == "openA11ySettings") {
                    start(Intent(android.provider.Settings.ACTION_ACCESSIBILITY_SETTINGS))
                    result.success(null); return@setMethodCallHandler
                }
                if (call.method == "clipboard") {
                    // 只有拿到焦点的窗口才读得到（悬浮窗卡片打开时）
                    val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                    val t = try { cm.primaryClip?.getItemAt(0)?.coerceToText(ctx)?.toString() } catch (e: Exception) { null }
                    result.success(t)
                    return@setMethodCallHandler
                }
                if (call.method == "latestScreenshot") {
                    try {
                        result.success(latestScreenshot())
                    } catch (e: Exception) {
                        result.error("shot", e.message ?: e.toString(), null)
                    }
                    return@setMethodCallHandler
                }
                if (call.method != "run") return@setMethodCallHandler result.notImplemented()
                @Suppress("UNCHECKED_CAST")
                val a = call.arguments as Map<String, Any?>
                try {
                    result.success(run(a))
                } catch (e: Exception) {
                    result.error("action", e.message ?: e.toString(), null)
                }
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
    }

    /** 相册里最新一张截图，拷到缓存目录；返回 {path, time} 或 null */
    private fun latestScreenshot(): Map<String, Any>? {
        val uri = android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val cols = arrayOf(
            android.provider.MediaStore.Images.Media._ID,
            android.provider.MediaStore.Images.Media.DATE_ADDED,
        )
        val sel = "${android.provider.MediaStore.Images.Media.RELATIVE_PATH} LIKE ? OR " +
            "${android.provider.MediaStore.Images.Media.DISPLAY_NAME} LIKE ?"
        ctx.contentResolver.query(uri, cols, sel, arrayOf("%creenshot%", "Screenshot%"),
            "${android.provider.MediaStore.Images.Media.DATE_ADDED} DESC")?.use { c ->
            if (!c.moveToFirst()) return null
            val id = c.getLong(0)
            val added = c.getLong(1) * 1000
            val item = android.content.ContentUris.withAppendedId(uri, id)
            val out = java.io.File(ctx.cacheDir, "shot_$id.jpg")
            if (!out.exists()) {
                // 压到宽 1080 以内、JPEG 85，上传和识别都快很多（原图常有 2~4MB）
                val opts = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                ctx.contentResolver.openInputStream(item)?.use { android.graphics.BitmapFactory.decodeStream(it, null, opts) }
                var sample = 1
                while (opts.outWidth / (sample * 2) >= 1080) sample *= 2
                val bmp = ctx.contentResolver.openInputStream(item)?.use {
                    android.graphics.BitmapFactory.decodeStream(it, null, android.graphics.BitmapFactory.Options().apply { inSampleSize = sample })
                } ?: throw Exception("截图读不出来")
                out.outputStream().use { bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, it) }
                bmp.recycle()
            }
            return mapOf("path" to out.absolutePath, "time" to added)
        } ?: throw Exception("没有相册权限，请在艾米设置里打开悬浮窗时允许读取照片")
    }

    private fun str(a: Map<String, Any?>, k: String) = (a[k] as? String)?.trim()?.takeIf { it.isNotEmpty() }
    private fun int(a: Map<String, Any?>, k: String) = (a[k] as? Number)?.toInt()

    private fun start(i: Intent) {
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        ctx.startActivity(i)
    }

    private fun run(a: Map<String, Any?>): String = when (a["action"]) {
        "alarm" -> {
            val h = int(a, "hour") ?: throw Exception("没听出几点")
            val m = int(a, "minute") ?: 0
            start(Intent(AlarmClock.ACTION_SET_ALARM)
                .putExtra(AlarmClock.EXTRA_HOUR, h).putExtra(AlarmClock.EXTRA_MINUTES, m)
                .putExtra(AlarmClock.EXTRA_MESSAGE, str(a, "message") ?: "艾米闹钟")
                .putExtra(AlarmClock.EXTRA_SKIP_UI, true))
            "已设 %02d:%02d 闹钟".format(h, m)
        }
        "timer" -> {
            val s = int(a, "seconds") ?: throw Exception("没听出多长时间")
            start(Intent(AlarmClock.ACTION_SET_TIMER)
                .putExtra(AlarmClock.EXTRA_LENGTH, s)
                .putExtra(AlarmClock.EXTRA_MESSAGE, str(a, "message") ?: "艾米计时")
                .putExtra(AlarmClock.EXTRA_SKIP_UI, true))
            if (s >= 60) "已开始 ${s / 60} 分钟${if (s % 60 > 0) " ${s % 60} 秒" else ""}倒计时" else "已开始 $s 秒倒计时"
        }
        "navigate" -> {
            val place = str(a, "place") ?: throw Exception("没听出去哪")
            val amap = Intent(Intent.ACTION_VIEW,
                Uri.parse("amapuri://route/plan/?sourceApplication=amy&dname=${Uri.encode(place)}&dev=0&t=3"))
                .setPackage("com.autonavi.minimap")
            if (amap.resolveActivity(ctx.packageManager) != null) {
                start(amap)
                AmyA11yService.instance?.armNavi()
                OverlayHider.hideWhile(ctx, "com.autonavi.minimap", "正在导航去${str(a, "name") ?: place}")
                if (AmyA11yService.instance != null) "正在导航去 $place" else "已规划去 $place 的路线（开启艾米无障碍后可自动开始导航）"
            } else {
                start(Intent(Intent.ACTION_VIEW, Uri.parse("geo:0,0?q=${Uri.encode(place)}")))
                "正在导航去 $place"
            }
        }
        "call" -> {
            val n = str(a, "number")
            if (n != null) {
                start(Intent(Intent.ACTION_DIAL, Uri.parse("tel:$n")))
                "已填好号码 $n，点拨号即可"
            } else {
                start(Intent(Intent.ACTION_DIAL))
                "没有${str(a, "contact") ?: "对方"}的号码，已打开拨号盘"
            }
        }
        "sms" -> {
            val n = str(a, "number") ?: ""
            start(Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:$n")).putExtra("sms_body", str(a, "body") ?: ""))
            "短信已填好，确认后点发送"
        }
        "open_app" -> {
            val name = str(a, "app") ?: throw Exception("没听出打开哪个 App")
            val pm = ctx.packageManager
            val apps = pm.queryIntentActivities(
                Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), PackageManager.MATCH_ALL)
            val hit = apps.firstOrNull { it.loadLabel(pm).toString() == name }
                ?: apps.firstOrNull { it.loadLabel(pm).toString().contains(name) || name.contains(it.loadLabel(pm).toString()) }
                ?: throw Exception("手机上没找到「$name」")
            start(pm.getLaunchIntentForPackage(hit.activityInfo.packageName) ?: throw Exception("「$name」打不开"))
            "已打开 ${hit.loadLabel(pm)}"
        }
        "flashlight" -> {
            val on = a["on"] as? Boolean ?: true
            val cm = ctx.getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val id = cm.cameraIdList.firstOrNull {
                cm.getCameraCharacteristics(it).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            } ?: throw Exception("没有闪光灯")
            cm.setTorchMode(id, on)
            if (on) "手电筒已打开" else "手电筒已关闭"
        }
        "search" -> {
            val q = str(a, "query") ?: throw Exception("没听出搜什么")
            start(Intent(Intent.ACTION_VIEW, Uri.parse("https://www.baidu.com/s?wd=${Uri.encode(q)}")))
            "正在搜索：$q"
        }
        else -> throw Exception("暂不支持这个动作")
    }
}
