"""SQLite 存储。单用户、低并发，直接用标准库 sqlite3。"""
import json
import sqlite3
import threading
import uuid
from datetime import datetime

from . import config

_local = threading.local()

SCHEMA = """
CREATE TABLE IF NOT EXISTS recordings (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    template TEXT NOT NULL DEFAULT 'meeting',
    mode TEXT NOT NULL DEFAULT 'mic',          -- mic: 只有麦克风; dual: 麦克风+系统声音
    source TEXT NOT NULL DEFAULT 'mac',        -- mac / android
    started_at TEXT,
    duration_sec REAL,
    status TEXT NOT NULL DEFAULT 'uploaded',   -- uploaded/transcribing/summarizing/done/failed
    error TEXT,
    tracks TEXT NOT NULL DEFAULT '{}',         -- {"mic": "文件名", "system": "文件名"}
    audio_deleted INTEGER NOT NULL DEFAULT 0,
    transcript TEXT,                           -- JSON: [{start,end,speaker,text}]
    report TEXT,                               -- Markdown
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS todos (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    notes TEXT NOT NULL DEFAULT '',
    due_at TEXT,
    remind_at TEXT,
    repeat TEXT NOT NULL DEFAULT 'none',       -- none/daily/weekly/monthly/yearly
    priority INTEGER NOT NULL DEFAULT 2,       -- 1 高 2 中 3 低
    status TEXT NOT NULL DEFAULT 'open',       -- open/done
    source TEXT NOT NULL DEFAULT 'manual',     -- manual/voice/meeting/file
    source_ref TEXT,                           -- 来源 id（录音/文件）
    source_hint TEXT,                          -- 原文证据，便于回看
    deleted INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_todos_updated ON todos(updated_at);

-- 「待你确认」：艾米拿不准的事情，出选择题问你
CREATE TABLE IF NOT EXISTS questions (
    id TEXT PRIMARY KEY,
    kind TEXT NOT NULL,                        -- todo / birthday
    question TEXT NOT NULL,
    draft TEXT NOT NULL,                       -- JSON：待确认的草稿
    options TEXT NOT NULL,                     -- JSON：[{label, patch}]，patch=null 表示忽略
    source TEXT,
    source_ref TEXT,
    status TEXT NOT NULL DEFAULT 'pending',    -- pending/answered/dismissed
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS birthdays (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    relation TEXT NOT NULL DEFAULT '',
    calendar TEXT NOT NULL DEFAULT 'solar',    -- solar 公历 / lunar 农历
    month INTEGER NOT NULL,
    day INTEGER NOT NULL,
    leap_month INTEGER NOT NULL DEFAULT 0,     -- 农历闰月
    birth_year INTEGER,
    note TEXT NOT NULL DEFAULT '',             -- 喜好、送过的礼物
    remind_days TEXT NOT NULL DEFAULT '[7,1,0]',
    deleted INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS files (
    id TEXT PRIMARY KEY,
    source TEXT NOT NULL,                      -- claude_code / claude_web / artifact / manual
    title TEXT NOT NULL,
    filename TEXT,                             -- 服务器上存储的文件名（纯链接时为空）
    mime TEXT,
    size INTEGER,
    sha256 TEXT,
    original_path TEXT,
    origin_url TEXT,
    project TEXT,
    deleted INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
-- 同一份文件被反复改写：旧内容留作历史版本（文件仍在磁盘上），主记录始终是最新版
CREATE TABLE IF NOT EXISTS file_versions (
    id TEXT PRIMARY KEY,
    file_id TEXT NOT NULL,
    filename TEXT NOT NULL,
    sha256 TEXT,
    size INTEGER,
    title TEXT,
    saved_at TEXT NOT NULL,                    -- 这个版本当初归档的时间
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_fv_file ON file_versions(file_id, saved_at);

-- 客户档案：同一客户的多次沟通串起来
CREATE TABLE IF NOT EXISTS clients (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    note TEXT NOT NULL DEFAULT '',             -- 我手写的备注
    profile TEXT,                              -- 艾米维护的档案（Markdown）：需求、方案、承诺、待跟进
    prep TEXT,                                 -- 最近一次生成的会前问题清单（Markdown）
    prep_at TEXT,
    deleted INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

-- 百炼花费：按天、按模型累计（估算，单价见 bailian.PRICES）
CREATE TABLE IF NOT EXISTS usage (
    day TEXT NOT NULL,
    model TEXT NOT NULL,
    calls INTEGER NOT NULL DEFAULT 0,
    input_tokens INTEGER NOT NULL DEFAULT 0,
    output_tokens INTEGER NOT NULL DEFAULT 0,
    seconds REAL NOT NULL DEFAULT 0,
    cost REAL NOT NULL DEFAULT 0,              -- 元
    PRIMARY KEY (day, model)
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_files_sha ON files(sha256) WHERE sha256 IS NOT NULL;
"""


def now() -> str:
    return datetime.now(config.TZ).isoformat(timespec="seconds")


def new_id() -> str:
    return uuid.uuid4().hex[:16]


def conn() -> sqlite3.Connection:
    c = getattr(_local, "conn", None)
    if c is None:
        c = sqlite3.connect(config.DB_PATH, timeout=30)
        c.row_factory = sqlite3.Row
        c.execute("PRAGMA journal_mode=WAL")
        c.execute("PRAGMA foreign_keys=ON")
        _local.conn = c
    return c


def init() -> None:
    conn().executescript(SCHEMA)
    cols = {r[1] for r in conn().execute("PRAGMA table_info(recordings)")}
    if "client_id" not in cols:  # 老库升级
        conn().execute("ALTER TABLE recordings ADD COLUMN client_id TEXT")
    if "speaker_count" not in cols:  # 参会人数，告诉转写服务能分得更准
        conn().execute("ALTER TABLE recordings ADD COLUMN speaker_count INTEGER")
    conn().execute("CREATE INDEX IF NOT EXISTS idx_rec_client ON recordings(client_id)")
    fcols = {r[1] for r in conn().execute("PRAGMA table_info(files)")}
    for col in ("client_id",        # 放进了哪个客户的分析报告
                "shelf_state",      # 书架同步：pending 等 Mac 发布 / published 已在书架 / failed
                "shelf_error",
                "suggest_dismissed",   # 不要再建议的客户 id（我点了 ✕）
                "content"):            # 抽取出的正文（全文搜索用），NULL = 还没抽取
        if col not in fcols:
            conn().execute(f"ALTER TABLE files ADD COLUMN {col} TEXT")
    # 待办功能已删除：旧的待办类「待你确认」一律关掉（todos 表的数据保留不动）
    conn().execute("UPDATE questions SET status='dismissed' WHERE kind='todo' AND status='pending'")
    conn().commit()


def row(r: sqlite3.Row | None, json_fields: tuple[str, ...] = ()) -> dict | None:
    if r is None:
        return None
    d = dict(r)
    for f in json_fields:
        if d.get(f) is not None:
            d[f] = json.loads(d[f])
    return d


def query(sql: str, args=(), json_fields: tuple[str, ...] = ()) -> list[dict]:
    return [row(r, json_fields) for r in conn().execute(sql, args).fetchall()]


def one(sql: str, args=(), json_fields: tuple[str, ...] = ()) -> dict | None:
    return row(conn().execute(sql, args).fetchone(), json_fields)


def execute(sql: str, args=()) -> None:
    conn().execute(sql, args)
    conn().commit()


def insert(table: str, data: dict) -> dict:
    data = dict(data)
    data.setdefault("id", new_id())
    ts = now()
    data.setdefault("created_at", ts)
    data.setdefault("updated_at", ts)
    cols = ",".join(data)
    marks = ",".join("?" for _ in data)
    execute(f"INSERT INTO {table} ({cols}) VALUES ({marks})", tuple(data.values()))
    return data


def update(table: str, id_: str, data: dict) -> None:
    if not data:
        return
    data = dict(data)
    data["updated_at"] = now()
    sets = ",".join(f"{k}=?" for k in data)
    execute(f"UPDATE {table} SET {sets} WHERE id=?", (*data.values(), id_))
