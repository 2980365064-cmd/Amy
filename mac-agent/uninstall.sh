#!/bin/bash
# 卸载艾米的 Claude 文件自动归档（保留 ~/.amy 里的日志和配置）
set -uo pipefail
LABEL=com.amy.downloads
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
/usr/bin/python3 - <<'EOF'
import json
from pathlib import Path
p = Path.home() / ".claude" / "settings.json"
if p.exists():
    cfg = json.loads(p.read_text())
    post = cfg.get("hooks", {}).get("PostToolUse", [])
    post[:] = [h for h in post if not any("amy_sync.py" in x.get("command", "") for x in h.get("hooks", []))]
    p.write_text(json.dumps(cfg, indent=2, ensure_ascii=False) + "\n")
    print("已移除 Claude Code hook")
EOF
echo "已卸载"
