#!/usr/bin/env python3
"""艾米 · Claude 文件自动归档（Mac）。只用 Python 标准库。

三个入口：
  amy_sync.py hook             Claude Code 的 PostToolUse hook（从 stdin 读事件 JSON）
                               - Write：Claude 写的文档（md/docx/pdf/html…）
                               - Artifact：发布的 artifact（本地 html + 链接）
                               - Bash：脚本生成的 docx/pptx/xlsx/pdf（扫描当前项目最近 3 分钟改过的）
  amy_sync.py scan-downloads   扫 ~/Downloads，只收「下载来源是 claude.ai」的文件（launchd 监听触发）
  amy_sync.py flush            重传之前因断网失败的文件

配置：~/.amy/config.json  {"server": "https://...", "token": "..."}
"""
from __future__ import annotations

import json
import mimetypes
import os
import plistlib
import re
import ssl
import subprocess
import sys
import time
import urllib.request
import uuid
from pathlib import Path

HOME = Path.home()
AMY_DIR = HOME / ".amy"
CONFIG = AMY_DIR / "config.json"
QUEUE = AMY_DIR / "queue.jsonl"
STATE = AMY_DIR / "downloads_seen.json"
LOG = AMY_DIR / "sync.log"

DOC_EXT = {".md", ".markdown", ".txt", ".docx", ".doc", ".pdf", ".pptx", ".xlsx", ".csv", ".html", ".htm"}
OFFICE_EXT = {".docx", ".pptx", ".xlsx", ".pdf"}
SKIP_DIRS = {".git", "node_modules", ".venv", "venv", "__pycache__", "build", "dist", ".dart_tool", "Pods",
             ".claude", "Library"}
# 这些文件 Claude 经常写，但不算「产出物」
SKIP_NAMES = {"README.md", "CLAUDE.md", "MEMORY.md", "CHANGELOG.md", "requirements.txt", "LICENSE.md"}
MAX_SIZE = 200 * 1024 * 1024


def log(msg: str) -> None:
    AMY_DIR.mkdir(exist_ok=True)
    with LOG.open("a") as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {msg}\n")


def load_config() -> dict | None:
    try:
        cfg = json.loads(CONFIG.read_text())
        return cfg if cfg.get("server") and cfg.get("token") else None
    except (OSError, ValueError):
        return None


# ---------------------------------------------------------------- 上传

def _multipart(fields: dict, file_path: Path | None) -> tuple[bytes, str]:
    boundary = uuid.uuid4().hex
    parts = []
    for k, v in fields.items():
        if v is None:
            continue
        parts.append(f'--{boundary}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode())
    if file_path is not None:
        mime = mimetypes.guess_type(file_path.name)[0] or "application/octet-stream"
        name = file_path.name.replace('"', "_")
        parts.append(f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="{name}"\r\n'
                     f'Content-Type: {mime}\r\n\r\n'.encode())
        parts.append(file_path.read_bytes())
        parts.append(b"\r\n")
    parts.append(f"--{boundary}--\r\n".encode())
    return b"".join(parts), f"multipart/form-data; boundary={boundary}"


def upload(item: dict) -> bool:
    """item: {source, path?, origin_url?, title?, project?}。成功返回 True；失败进队列。"""
    cfg = load_config()
    if not cfg:
        log("未配置 ~/.amy/config.json，跳过")
        return False
    path = Path(item["path"]) if item.get("path") else None
    if path is not None and (not path.is_file() or path.stat().st_size > MAX_SIZE):
        log(f"跳过（不存在或太大）: {path}")
        return True
    fields = {
        "source": item["source"],
        "title": item.get("title") or (path.name if path else None),
        "original_path": str(path) if path else None,
        "origin_url": item.get("origin_url"),
        "project": item.get("project"),
    }
    body, ctype = _multipart(fields, path)
    req = urllib.request.Request(cfg["server"].rstrip("/") + "/api/files", data=body, method="POST",
                                 headers={"Authorization": f"Bearer {cfg['token']}", "Content-Type": ctype})
    try:
        with urllib.request.urlopen(req, timeout=60, context=ssl.create_default_context()) as r:
            res = json.loads(r.read())
        log(f"已归档 [{item['source']}] {fields['title']}{'（重复）' if res.get('duplicate') else ''}")
        return True
    except Exception as e:  # noqa: BLE001
        log(f"上传失败，稍后重试: {fields['title']} ({e})")
        with QUEUE.open("a") as f:
            f.write(json.dumps(item, ensure_ascii=False) + "\n")
        return False


def flush() -> None:
    if not QUEUE.exists():
        return
    items = [json.loads(line) for line in QUEUE.read_text().splitlines() if line.strip()]
    QUEUE.unlink()
    for i, it in enumerate(items):
        if not upload(it):  # 失败的这条 upload 已经写回队列
            with QUEUE.open("a") as f:
                for r in items[i + 1:]:
                    f.write(json.dumps(r, ensure_ascii=False) + "\n")
            return


# ---------------------------------------------------------------- Claude Code hook

def project_name(cwd: str | None) -> str | None:
    if not cwd:
        return None
    p = Path(cwd)
    return None if p == HOME else p.name


def is_doc(path: Path) -> bool:
    return path.suffix.lower() in DOC_EXT and path.name not in SKIP_NAMES and not any(
        part in SKIP_DIRS for part in path.parts)


def recent_office_files(root: Path, seconds: int = 180, max_depth: int = 3) -> list[Path]:
    now, out = time.time(), []
    if root == HOME:  # 在家目录下不做全盘扫描
        max_depth = 1
    for dirpath, dirnames, filenames in os.walk(root):
        depth = len(Path(dirpath).relative_to(root).parts)
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS and not d.startswith(".")] if depth < max_depth else []
        for fn in filenames:
            p = Path(dirpath) / fn
            if p.suffix.lower() in OFFICE_EXT and not fn.startswith("~$"):
                try:
                    if now - p.stat().st_mtime < seconds:
                        out.append(p)
                except OSError:
                    pass
    return out


def html_title(path: Path) -> str | None:
    """Artifact 本地文件名常是 report/think，网页的 <title> 才是报告真名"""
    if path.suffix.lower() not in (".html", ".htm") or not path.is_file():
        return None
    try:
        with path.open(encoding="utf-8", errors="ignore") as f:
            m = re.search(r"<title[^>]*>(.*?)</title>", f.read(20000), re.S | re.I)
        return m.group(1).strip() or None if m else None
    except OSError:
        return None


def hook() -> None:
    try:
        ev = json.load(sys.stdin)
    except ValueError:
        return
    # 立刻返回，不拖慢 Claude Code；上传在后台子进程里做
    if os.fork() > 0:
        return
    os.setsid()
    tool = ev.get("tool_name", "")
    tin = ev.get("tool_input") or {}
    cwd = ev.get("cwd")
    proj = project_name(cwd)

    if tool == "Write":
        p = Path(tin.get("file_path", ""))
        if p.name and is_doc(p):
            upload({"source": "claude_code", "path": str(p), "project": proj, "title": html_title(p)})
    elif tool == "Artifact":
        resp = json.dumps(ev.get("tool_response") or "", ensure_ascii=False)
        m = re.search(r"https://claude\.ai/(?:code/)?artifact/[\w-]+", resp)
        fp = tin.get("file_path")
        if fp or m:
            upload({"source": "artifact", "path": fp if fp and Path(fp).is_file() else None,
                    "origin_url": m.group(0) if m else None, "project": proj,
                    "title": tin.get("title") or (html_title(Path(fp)) if fp else None) or (Path(fp).stem if fp else None)})
    elif tool == "Bash" and cwd:
        for p in recent_office_files(Path(cwd)):
            upload({"source": "claude_code", "path": str(p), "project": proj})
    flush()


# ---------------------------------------------------------------- ~/Downloads

def where_froms(path: Path) -> list[str]:
    """macOS 下载文件会带 kMDItemWhereFroms 扩展属性，记录下载来源网址。"""
    try:
        raw = subprocess.run(["xattr", "-px", "com.apple.metadata:kMDItemWhereFroms", str(path)],
                             capture_output=True, text=True, timeout=5).stdout
        if not raw.strip():
            return []
        return [str(x) for x in plistlib.loads(bytes.fromhex("".join(raw.split())))]
    except Exception:  # noqa: BLE001
        return []


def scan_downloads() -> None:
    dl = HOME / "Downloads"
    try:
        seen = set(json.loads(STATE.read_text()))
    except (OSError, ValueError):
        seen = set()
    first_run = not STATE.exists()
    for p in dl.iterdir() if dl.exists() else []:
        if not p.is_file() or p.name.startswith(".") or p.suffix in (".crdownload", ".download", ".part"):
            continue
        key = f"{p.name}:{int(p.stat().st_mtime)}"
        if key in seen:
            continue
        seen.add(key)
        if first_run:
            continue  # 第一次运行只记录现有文件，不把历史下载全传上去
        if any("claude.ai" in u or "anthropic.com" in u for u in where_froms(p)):
            upload({"source": "claude_web", "path": str(p)})
    AMY_DIR.mkdir(exist_ok=True)
    STATE.write_text(json.dumps(sorted(seen)[-5000:]))
    flush()


def main() -> None:
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    try:
        if cmd == "hook":
            hook()
        elif cmd == "scan-downloads":
            scan_downloads()
        elif cmd == "flush":
            flush()
        else:
            print(__doc__)
    except Exception as e:  # noqa: BLE001  绝不能让 hook 报错打断 Claude Code
        log(f"出错: {e!r}")


if __name__ == "__main__":
    main()
