"""手机 ↔ Mac 上的 Claude Code 中转。

手机发消息 → 存库（assistant 消息状态 pending）→ Mac 端 agent 长轮询取任务 →
在 Mac 上跑 `claude -p` → 边跑边回传进度 → 完成后写回结果。
服务器不执行任何命令，只做排队和转发。
"""
import asyncio
import time
from typing import Literal

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel

from . import db

router = APIRouter()

SCHEMA = """
CREATE TABLE IF NOT EXISTS claude_sessions (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL DEFAULT '',
    project TEXT NOT NULL,                     -- ~/Desktop/项目 下的文件夹名
    mode TEXT NOT NULL DEFAULT 'edit',         -- read 只读 / edit 可改文件 / full 可执行命令
    claude_sid TEXT,                           -- Claude Code 的 session_id，用于 --resume 续聊
    deleted INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS claude_msgs (
    id TEXT PRIMARY KEY,
    session_id TEXT NOT NULL,
    role TEXT NOT NULL,                        -- user / assistant
    text TEXT NOT NULL DEFAULT '',
    progress TEXT NOT NULL DEFAULT '',         -- 运行中的过程（调用了哪些工具）
    status TEXT NOT NULL DEFAULT 'done',       -- pending/running/done/failed/cancelled
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_claude_msgs_session ON claude_msgs(session_id, created_at);
"""

_agent = {"last_seen": 0.0, "projects": []}
_wake = asyncio.Event()  # 有新任务时叫醒长轮询
_cancel: set[str] = set()


def init() -> None:
    db.conn().executescript(SCHEMA)
    # 服务重启时还在跑的任务无从继续
    db.execute("UPDATE claude_msgs SET status='failed', text='服务器重启，任务中断' "
               "WHERE status IN ('pending','running')")


def _session(sid: str) -> dict:
    s = db.one("SELECT * FROM claude_sessions WHERE id=? AND deleted=0", (sid,))
    if not s:
        raise HTTPException(404, "会话不存在")
    return s


def _online() -> bool:
    return time.time() - _agent["last_seen"] < 60


# ---------------------------------------------------------------- 手机端

@router.get("/status")
def status():
    return {"online": _online(), "projects": _agent["projects"]}


@router.get("/sessions")
def list_sessions():
    return db.query("SELECT s.*, (SELECT text FROM claude_msgs m WHERE m.session_id=s.id AND m.role='user' "
                    "ORDER BY created_at DESC LIMIT 1) AS last_text FROM claude_sessions s "
                    "WHERE deleted=0 ORDER BY updated_at DESC")


class SessionIn(BaseModel):
    project: str
    mode: Literal["read", "edit", "full"] = "edit"
    title: str = ""


@router.post("/sessions")
def create_session(body: SessionIn):
    if "/" in body.project or body.project.startswith("."):
        raise HTTPException(400, "项目名不合法")
    return db.insert("claude_sessions", body.model_dump())


class SessionPatch(BaseModel):
    title: str | None = None
    mode: Literal["read", "edit", "full"] | None = None


@router.patch("/sessions/{sid}")
def patch_session(sid: str, body: SessionPatch):
    _session(sid)
    db.update("claude_sessions", sid, body.model_dump(exclude_none=True))
    return _session(sid)


@router.delete("/sessions/{sid}")
def delete_session(sid: str):
    _session(sid)
    db.update("claude_sessions", sid, {"deleted": 1})
    return {"ok": True}


@router.get("/sessions/{sid}/messages")
def list_messages(sid: str):
    _session(sid)
    return db.query("SELECT * FROM claude_msgs WHERE session_id=? ORDER BY created_at, rowid", (sid,))


class MsgIn(BaseModel):
    text: str


@router.post("/sessions/{sid}/messages")
def send_message(sid: str, body: MsgIn):
    s = _session(sid)
    text = body.text.strip()
    if not text:
        raise HTTPException(400, "消息为空")
    if db.one("SELECT 1 FROM claude_msgs WHERE session_id=? AND status IN ('pending','running')", (sid,)):
        raise HTTPException(409, "上一条还没回复完")
    db.insert("claude_msgs", {"session_id": sid, "role": "user", "text": text})
    reply = db.insert("claude_msgs", {"session_id": sid, "role": "assistant", "status": "pending"})
    db.update("claude_sessions", sid, {"title": s["title"] or text[:30]})
    _wake.set()
    return reply


@router.post("/messages/{mid}/cancel")
def cancel(mid: str):
    m = db.one("SELECT * FROM claude_msgs WHERE id=?", (mid,))
    if not m or m["status"] not in ("pending", "running"):
        raise HTTPException(400, "这条已经结束了")
    if m["status"] == "pending":
        db.update("claude_msgs", mid, {"status": "cancelled", "text": "已取消"})
    else:
        _cancel.add(mid)
    return {"ok": True}


# ---------------------------------------------------------------- Mac 端 agent

class PollIn(BaseModel):
    projects: list[str] = []
    running: list[str] = []  # agent 正在跑的消息 id


@router.post("/agent/poll")
async def agent_poll(body: PollIn):
    """长轮询：最多等 25 秒，有任务立刻返回。"""
    _agent["last_seen"] = time.time()
    _agent["projects"] = body.projects
    deadline = time.time() + 25
    while True:
        cancels = [m for m in body.running if m in _cancel]
        job = db.one("SELECT m.id AS msg_id, m.session_id, s.project, s.mode, s.claude_sid FROM claude_msgs m "
                     "JOIN claude_sessions s ON s.id=m.session_id WHERE m.status='pending' ORDER BY m.created_at LIMIT 1")
        if job or cancels:
            if job:
                prompt = db.one("SELECT text FROM claude_msgs WHERE session_id=? AND role='user' "
                                "ORDER BY created_at DESC, rowid DESC LIMIT 1", (job["session_id"],))
                job["prompt"] = prompt["text"] if prompt else ""
                db.update("claude_msgs", job["msg_id"], {"status": "running"})
            for m in cancels:
                _cancel.discard(m)
            return {"job": job, "cancel": cancels}
        left = deadline - time.time()
        if left <= 0:
            return {"job": None, "cancel": []}
        _wake.clear()
        try:
            await asyncio.wait_for(_wake.wait(), timeout=min(left, 5))
        except asyncio.TimeoutError:
            pass
        _agent["last_seen"] = time.time()


class ProgressIn(BaseModel):
    msg_id: str
    progress: str = ""
    text: str = ""
    claude_sid: str | None = None


@router.post("/agent/progress")
def agent_progress(body: ProgressIn):
    _agent["last_seen"] = time.time()
    db.update("claude_msgs", body.msg_id, {"progress": body.progress[-8000:], "text": body.text})
    _save_sid(body.msg_id, body.claude_sid)
    return {"cancel": body.msg_id in _cancel}


class DoneIn(BaseModel):
    msg_id: str
    status: Literal["done", "failed", "cancelled"]
    text: str
    progress: str = ""
    claude_sid: str | None = None


@router.post("/agent/done")
def agent_done(body: DoneIn):
    _agent["last_seen"] = time.time()
    _cancel.discard(body.msg_id)
    db.update("claude_msgs", body.msg_id, {"status": body.status, "text": body.text, "progress": body.progress[-8000:]})
    _save_sid(body.msg_id, body.claude_sid)
    return {"ok": True}


def _save_sid(msg_id: str, sid: str | None) -> None:
    if not sid:
        return
    m = db.one("SELECT session_id FROM claude_msgs WHERE id=?", (msg_id,))
    if m:
        db.update("claude_sessions", m["session_id"], {"claude_sid": sid})

