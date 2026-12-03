package com.amy.amy

import android.annotation.SuppressLint
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/** 下拉通知栏里的「艾米录音」开关：点一下开录，录音中再点一下停止 */
class RecordTileService : TileService() {
    override fun onStartListening() {
        val tile = qsTile ?: return
        val on = AmyShortcuts.isRecording(this)
        tile.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = if (on) "艾米录音中" else "艾米录音"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) tile.subtitle = if (on) "点一下停止" else "点一下开录"
        tile.updateTile()
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    override fun onClick() {
        val go = {
            if (Build.VERSION.SDK_INT >= 34) {
                startActivityAndCollapse(AmyShortcuts.quickPending(this, "record_toggle", 100))
            } else {
                @Suppress("DEPRECATION")
                startActivityAndCollapse(AmyShortcuts.quickIntent(this, "record_toggle"))
            }
        }
        // 锁屏时先解锁再打开（录音页要弹标题框）
        if (isLocked) unlockAndRun(go) else go()
    }
}
