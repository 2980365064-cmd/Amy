package com.amy.amy

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 从邮箱 / 文件管理里“用 艾米 打开”微信、支付宝账单：
 * 把文件拷到缓存目录，再通过 amy/incoming 通道把路径交给 Flutter 的记账页导入。
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var initial: List<String> = emptyList()
    private var initialQuick: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        initialQuick = quickAction(intent)
        initial = copyIncoming(intent)
        // 进程刚起来不可能在录音（上次被杀时录音也一起没了），清掉残留状态
        if (savedInstanceState == null && initialQuick == null) AmyShortcuts.setRecording(this, false)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "amy/incoming").also {
            it.setMethodCallHandler { call, result ->
                if (call.method == "initial") {
                    result.success(initial)
                    initial = emptyList()
                } else if (call.method == "recordingState") {
                    AmyShortcuts.setRecording(this, call.arguments == true)
                    result.success(null)
                } else if (call.method == "initialQuick") {
                    result.success(initialQuick)
                    initialQuick = null
                } else {
                    result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        quickAction(intent)?.let { channel?.invokeMethod("quick", it); return }
        val files = copyIncoming(intent)
        if (files.isNotEmpty()) channel?.invokeMethod("files", files)
    }

    /** 悬浮窗按钮：amy://quick/<动作> */
    private fun quickAction(intent: Intent?): String? =
        intent?.data?.takeIf { it.scheme == "amy" && it.host == "quick" }?.lastPathSegment

    @Suppress("DEPRECATION")
    private fun copyIncoming(intent: Intent?): List<String> {
        intent ?: return emptyList()
        if (quickAction(intent) != null) return emptyList()
        val uris: List<Uri> = when (intent.action) {
            Intent.ACTION_VIEW -> listOfNotNull(intent.data)
            Intent.ACTION_SEND -> listOfNotNull(intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri)
            Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
            else -> emptyList()
        }
        val dir = File(cacheDir, "incoming").apply { mkdirs() }
        return uris.mapNotNull { uri ->
            runCatching {
                val name = displayName(uri).replace('/', '_')
                val out = File(dir, "${System.currentTimeMillis()}_$name")
                contentResolver.openInputStream(uri)?.use { input -> out.outputStream().use { input.copyTo(it) } }
                out.absolutePath
            }.getOrNull()
        }
    }

    private fun displayName(uri: Uri): String =
        runCatching {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        }.getOrNull() ?: uri.lastPathSegment?.substringAfterLast('/') ?: "账单文件"
}
