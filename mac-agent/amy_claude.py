#!/usr/bin/env python3
"""艾米 ↔ Mac 上的 Claude Code。

常驻运行（launchd KeepAlive），向艾米服务器长轮询任务；拿到手机发来的消息后，
在 ~/Desktop/项目/<项目> 里执行 `claude -p`，边跑边回传进度，结束后回传结果。

权限模式（手机端每个会话可选）：
  read  只读：读文件、搜索、查网页
  edit  可改文件：再加写文件、改文件（默认）
  full  可执行命令：再加 Bash
没在白名单里的工具，Claude 会被拒绝使用。

另外每分钟和服务器对一次「放进客户分析报告」的 Claude 文件：写进 ~/Desktop/项目/客户分析报告/docs/<客户>/，
有变化就跑 书架/deploy.sh reports 发布到书架（书里按客户分组）。

配置沿用 ~/.amy/config.json；日志 ~/.amy/claude.log
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import ssl
import subprocess
import threading
import time
import urllib.request
from pathlib import Path

HOME = Path.home()
AMY = HOME / ".amy"
PROJECTS = HOME / "Desktop" / "项目"
LOG = AMY / "claude.log"
CLAUDE = shutil.which("claude") or str(HOME / ".local" / "bin" / "claude")
TIMEOUT = 30 * 60  # 单条任务最长 30 分钟

TOOLS = {
    "read": ["Read", "Glob", "Grep", "WebSearch", "WebFetch", "TodoWrite"],
    "edit": ["Read", "Glob", "Grep", "WebSearch", "WebFetch", "TodoWrite", "Edit", "Write", "NotebookEdit"],
    "full": ["Read", "Glob", "Grep", "WebSearch", "WebFetch", "TodoWrite", "Edit", "Write", "NotebookEdit", "Bash"],
}

running: dict[str, subprocess.Popen] = {}
lock = threading.Lock()


def log(msg: str) -> None:
    with LOG.open("a", encoding="utf-8") as f:
        f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + msg + "\n")


def cfg() -> dict:
    return json.loads((AMY / "config.json").read_text())


_ctx = ssl.create_default_context()


def post(path: str, data: dict, timeout: int = 40) -> dict:
    c = cfg()
    req = urllib.request.Request(
        c["server"].rstrip("/") + path,
        data=json.dumps(data).encode(),
        headers={"Authorization": f"Bearer {c['token']}", "Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=timeout, context=_ctx) as r:
        return json.loads(r.read() or b"{}")


def get(path: str, timeout: int = 40) -> bytes:
    c = cfg()
    url = path if path.startswith("http") else c["server"].rstrip("/") + path
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {c['token']}"})
    with urllib.request.urlopen(req, timeout=timeout, context=_ctx) as r:
        return r.read()


# ---------------------------------------------------------------- 书架「客户分析报告」

REPORTS = PROJECTS / "客户分析报告"
DEPLOY = PROJECTS / "书架" / "deploy.sh"
SHELF_STATE = AMY / "shelf_state.json"
SHELF_EVERY = 60


def _safe(name: str) -> str:
    return re.sub(r'[\\/:*?"<>|\n]+', "_", name).strip(" .") or "未命名"


def _yaml(v: str) -> str:
    return json.dumps(v, ensure_ascii=False)  # JSON 字符串也是合法的 YAML 字符串


def shelf_doc(f: dict, asset: str) -> str:
    sub = " · ".join(x for x in ["来自 Claude", f.get("project") or ""] if x)
    return (f"---\ntitle: {_yaml(f['title'])}\nsubtitle: {_yaml(sub)}\ndate: {f['created_at'][:10]}\n"
            f"client: {_yaml(f['client_name'])}\nslug: amy-{f['id']}\namy_file: {f['id']}\n---\n\n"
            f"# {f['title']}\n\n[在新窗口全屏打开]({asset})\n\n"
            f'<iframe src="{asset}" style="width:100%;height:88vh;border:1px solid #e5e5ea;border-radius:8px" '
            f'loading="lazy"></iframe>\n')


def sync_shelf() -> None:
    """把服务器上「放进客户分析报告」的文件落到书稿里；返回前如有变化就发布"""
    if not (REPORTS / "docs").is_dir():
        return
    want = json.loads(get("/api/files/shelf"))
    try:
        state = json.loads(SHELF_STATE.read_text())
    except (OSError, ValueError):
        state = {}
    docs, assets = REPORTS / "docs", REPORTS / "docs" / "assets" / "amy"
    changed = False
    keep = set()
    for f in want:
        key = hashlib.sha1(f"{f['sha256']}|{f['title']}|{f['client_name']}".encode()).hexdigest()
        md = docs / _safe(f["client_name"]) / f"amy-{f['id']}.md"
        keep.add(md)
        if state.get(f["id"]) == key and md.exists():
            continue
        link = post(f"/api/files/{f['id']}/view-link", {})
        page = get(link.get("url") or link["path"], timeout=120)  # 服务器已转成网页（Excel/Word/PPT 也是）
        ext = ".pdf" if page[:5] == b"%PDF-" else ".html"
        assets.mkdir(parents=True, exist_ok=True)
        for old in assets.glob(f"{f['id']}.*"):
            old.unlink()
        (assets / f"{f['id']}{ext}").write_bytes(page)
        md.parent.mkdir(parents=True, exist_ok=True)
        md.write_text(shelf_doc(f, f"assets/amy/{f['id']}{ext}"), encoding="utf-8")
        state[f["id"]] = key
        changed = True
        log(f"书架：放进「{f['client_name']}」 {f['title']}")
    # 拿出来的 / 换了客户的：删掉旧书稿
    ids = {f["id"] for f in want}
    for md in docs.glob("*/amy-*.md"):
        if md not in keep:
            md.unlink()
            changed = True
            log(f"书架：撤下 {md.relative_to(docs)}")
            if not any(md.parent.iterdir()):
                md.parent.rmdir()
    for a in assets.glob("*") if assets.is_dir() else []:
        if a.stem not in ids:
            a.unlink()
            changed = True
    for k in [k for k in state if k not in ids]:
        del state[k]
    SHELF_STATE.write_text(json.dumps(state))
    if changed:
        env = dict(os.environ, PATH=f"{HOME}/.local/node/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin")
        r = subprocess.run(["/bin/zsh", str(DEPLOY), "reports"], cwd=DEPLOY.parent, env=env,
                           capture_output=True, text=True, timeout=600)
        if r.returncode != 0:
            err = (r.stdout + r.stderr)[-800:]
            log(f"书架：发布失败 {err}")
            SHELF_STATE.unlink(missing_ok=True)  # 下一轮重来
            post("/api/files/shelf/report", {"failed": sorted(ids), "error": err})
            return
        log("书架：已发布")
    # 告诉服务器哪些已经在书架上了（手机上显示「已在书架」）
    todo = [f["id"] for f in want if f.get("shelf_state") != "published"]
    if todo:
        post("/api/files/shelf/report", {"published": todo})


def shelf_loop() -> None:
    while True:
        try:
            sync_shelf()
        except Exception as e:  # noqa: BLE001
            log(f"书架同步出错：{e!r}")
        time.sleep(SHELF_EVERY)


def projects() -> list[str]:
    if not PROJECTS.is_dir():
        return []
    return sorted(p.name for p in PROJECTS.iterdir() if p.is_dir() and not p.name.startswith("."))


def describe_tool(name: str, inp: dict) -> str:
    for k in ("file_path", "path", "pattern", "command", "url", "query"):
        if inp.get(k):
            v = str(inp[k]).replace(str(HOME), "~")
            return f"🔧 {name} {v[:120]}"
    return f"🔧 {name}"


def run_job(job: dict) -> None:
    mid = job["msg_id"]
    cwd = PROJECTS / job["project"]
    if not cwd.is_dir():
        post("/api/claude/agent/done", {"msg_id": mid, "status": "failed", "text": f"Mac 上找不到项目：{job['project']}"})
        return
    tools = TOOLS.get(job["mode"], TOOLS["edit"])
    cmd = [CLAUDE, "-p", job["prompt"], "--output-format", "stream-json", "--verbose",
           "--tools", ",".join(tools), "--allowedTools", ",".join(tools), "--permission-mode", "dontAsk"]
    if job.get("claude_sid"):
        cmd += ["--resume", job["claude_sid"]]
    env = dict(os.environ, PATH=f"{HOME}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin")
    log(f"开始 {mid} [{job['project']}/{job['mode']}] {job['prompt'][:60]!r}")
    p = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, text=True)
    with lock:
        running[mid] = p
    steps: list[str] = []
    texts: list[str] = []
    sid = job.get("claude_sid")
    result, is_error, cancelled = None, False, False
    last_push = 0.0
    start = time.time()
    try:
        for line in p.stdout:  # type: ignore[union-attr]
            try:
                ev = json.loads(line)
            except ValueError:
                continue
            sid = ev.get("session_id") or sid
            if ev.get("type") == "assistant":
                for blk in ev.get("message", {}).get("content", []):
                    if blk.get("type") == "text" and blk.get("text", "").strip():
                        texts.append(blk["text"].strip())
                    elif blk.get("type") == "tool_use":
                        steps.append(describe_tool(blk.get("name", ""), blk.get("input") or {}))
            elif ev.get("type") == "result":
                result = ev.get("result")
                is_error = bool(ev.get("is_error"))
            if time.time() - last_push > 2:
                last_push = time.time()
                try:
                    r = post("/api/claude/agent/progress",
                             {"msg_id": mid, "progress": "\n".join(steps), "text": "\n\n".join(texts), "claude_sid": sid})
                    if r.get("cancel"):
                        cancelled = True
                        p.terminate()
                except Exception as e:
                    log(f"回传进度失败 {e}")
            if time.time() - start > TIMEOUT:
                p.terminate()
                is_error, result = True, "超过 30 分钟，已停止"
        p.wait(timeout=30)
    except Exception as e:
        p.kill()
        is_error, result = True, f"运行出错：{e}"
    finally:
        with lock:
            running.pop(mid, None)
    if cancelled or p.returncode == -15 and result is None:
        status, text = "cancelled", "\n\n".join(texts) or "已取消"
    elif result is None or (p.returncode and not texts):
        err = (p.stderr.read() if p.stderr else "")[-1500:]  # type: ignore[union-attr]
        status, text = "failed", f"Claude 没有正常结束（退出码 {p.returncode}）\n{err}".strip()
    else:
        status = "failed" if is_error else "done"
        text = result or "\n\n".join(texts)
    for _ in range(5):
        try:
            post("/api/claude/agent/done",
                 {"msg_id": mid, "status": status, "text": text, "progress": "\n".join(steps), "claude_sid": sid})
            break
        except Exception as e:
            log(f"回传结果失败，稍后重试 {e}")
            time.sleep(5)
    log(f"结束 {mid} {status} 用时 {int(time.time() - start)}s")


def main() -> None:
    log(f"启动，claude={CLAUDE}")
    threading.Thread(target=shelf_loop, daemon=True).start()
    while True:
        try:
            with lock:
                ids = list(running)
            r = post("/api/claude/agent/poll", {"projects": projects(), "running": ids}, timeout=40)
            for mid in r.get("cancel") or []:
                with lock:
                    p = running.get(mid)
                if p:
                    p.terminate()
            if r.get("job"):
                threading.Thread(target=run_job, args=(r["job"],), daemon=True).start()
        except Exception as e:
            log(f"连不上服务器：{e}")
            time.sleep(10)


if __name__ == "__main__":
    main()
