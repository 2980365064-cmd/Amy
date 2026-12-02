#!/bin/bash
# 安装艾米的 Claude 文件自动归档：
#   1. 写入 ~/.amy/config.json（服务器地址、令牌）
#   2. launchd 监听 ~/Downloads，有新文件就检查是否来自 claude.ai
#   3. 在 ~/.claude/settings.json 加 PostToolUse hook（会先备份）
# 用法：./install.sh https://你的服务器地址 你的令牌
set -euo pipefail

SERVER="${1:?用法: ./install.sh <服务器地址> <令牌>}"
TOKEN="${2:?用法: ./install.sh <服务器地址> <令牌>}"
AMY="$HOME/.amy"
PY=/usr/bin/python3
HERE="$(cd "$(dirname "$0")" && pwd)"
LABEL=com.amy.downloads
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

mkdir -p "$AMY"
cp "$HERE/amy_sync.py" "$AMY/amy_sync.py"
chmod +x "$AMY/amy_sync.py"
umask 077
printf '{"server": "%s", "token": "%s"}\n' "$SERVER" "$TOKEN" > "$AMY/config.json"
umask 022

# ---- 启动器小 App：完全磁盘访问授权给它，而不是给系统 python3
APP="$HOME/Applications/AmySync.app"
mkdir -p "$APP/Contents/MacOS"
clang -O2 -o "$APP/Contents/MacOS/AmySync" "$HERE/amysync.c"
cp "$HERE/AmySync.Info.plist" "$APP/Contents/Info.plist"
codesign --force -s - --identifier com.amy.sync "$APP"

# ---- launchd：~/Downloads 有变化就扫描；另外每 10 分钟重传一次失败的
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>$APP/Contents/MacOS/AmySync</string></array>
  <key>WatchPaths</key><array><string>$HOME/Downloads</string></array>
  <key>StartInterval</key><integer>600</integer>
  <key>ThrottleInterval</key><integer>5</integer>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

# ---- Claude Code hook
"$PY" - "$AMY/amy_sync.py" <<'EOF'
import json, shutil, sys, time
from pathlib import Path
script = sys.argv[1]
p = Path.home() / ".claude" / "settings.json"
p.parent.mkdir(exist_ok=True)
cfg = json.loads(p.read_text()) if p.exists() else {}
if p.exists():
    shutil.copy(p, p.with_suffix(f".json.bak-{time.strftime('%Y%m%d%H%M%S')}"))
cmd = f"/usr/bin/python3 {script} hook"
post = cfg.setdefault("hooks", {}).setdefault("PostToolUse", [])
post[:] = [h for h in post if not any("amy_sync.py" in x.get("command", "") for x in h.get("hooks", []))]
post.append({"matcher": "Write|Artifact|Bash", "hooks": [{"type": "command", "command": cmd, "timeout": 10}]})
p.write_text(json.dumps(cfg, indent=2, ensure_ascii=False) + "\n")
print(f"已写入 Claude Code hook: {p}")
EOF

echo "请在 系统设置→隐私与安全性→完全磁盘访问权限 里添加 $APP"
echo "安装完成。日志：$AMY/sync.log"
echo "注意：第一次扫描只记录 ~/Downloads 里已有的文件，不会把历史下载都传上去。"
