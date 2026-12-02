"""录音处理流水线：转写 → 总结报告；以及语音/文字解析成生日、手机动作。"""
import asyncio
import hashlib
import hmac
import json
import logging
import re
import time
from datetime import datetime, timedelta

from . import bailian, books, config, db, prompts

log = logging.getLogger("amy.pipeline")

_queue: asyncio.Queue[str] = asyncio.Queue()
WEEKDAYS = "一二三四五六日"


# ---------------------------------------------------------------- 音频签名链接

def sign(rec_id: str, track: str, exp: int) -> str:
    msg = f"{rec_id}/{track}/{exp}".encode()
    return hmac.new(config.SIGN_SECRET.encode(), msg, hashlib.sha256).hexdigest()


def verify(rec_id: str, track: str, exp: int, sig: str) -> bool:
    return exp > time.time() and hmac.compare_digest(sign(rec_id, track, exp), sig)


async def audio_url(rec: dict, track: str) -> str:
    path = config.AUDIO_DIR / rec["tracks"][track]
    if config.PUBLIC_BASE_URL:
        exp = int(time.time()) + 6 * 3600
        return f"{config.PUBLIC_BASE_URL}/public/audio/{rec['id']}/{track}?exp={exp}&sig={sign(rec['id'], track, exp)}"
    return await bailian.upload_temp(path, config.ASR_MODEL)


# ---------------------------------------------------------------- 后台队列

def enqueue(rec_id: str) -> None:
    _queue.put_nowait(rec_id)


async def worker() -> None:
    # 启动时把上次没处理完的接着做
    for r in db.query("SELECT id FROM recordings WHERE status IN ('uploaded','transcribing','summarizing')"):
        enqueue(r["id"])
    while True:
        rec_id = await _queue.get()
        try:
            await process_recording(rec_id)
        except Exception as e:  # noqa: BLE001
            log.exception("处理录音 %s 失败", rec_id)
            db.update("recordings", rec_id, {"status": "failed", "error": str(e)[:500]})
        finally:
            _queue.task_done()


def get_recording(rec_id: str) -> dict | None:
    return db.one("SELECT * FROM recordings WHERE id=?", (rec_id,), ("tracks", "transcript"))


async def process_recording(rec_id: str, *, retranscribe: bool = False) -> None:
    rec = get_recording(rec_id)
    if not rec:
        return
    if rec["transcript"] is None or retranscribe:
        db.update("recordings", rec_id, {"status": "transcribing", "error": None})
        segments = await transcribe_recording(rec)
        db.update("recordings", rec_id, {"transcript": json.dumps(segments, ensure_ascii=False)})
        rec["transcript"] = segments

    db.update("recordings", rec_id, {"status": "summarizing"})
    if rec["template"] == "auto":
        await classify(rec)
    report = await make_report(rec)
    db.update("recordings", rec_id, {"report": report})
    if rec.get("client_id"):
        try:
            await update_client_profile(rec["client_id"], rec, report)
        except Exception:  # noqa: BLE001  档案更新失败不影响报告
            log.exception("更新客户档案失败 %s", rec["client_id"])
    db.update("recordings", rec_id, {"status": "done"})


async def transcribe_recording(rec: dict) -> list[dict]:
    """mic 轨是“我”（双轨时）或现场所有人（单轨时）；system 轨是线上会议里的其他人。"""
    tracks = rec["tracks"]
    dual = "system" in tracks
    jobs = {}
    for name in tracks:
        url = await audio_url(rec, name)
        # 双轨时 mic 只有我一个人，不需要区分说话人
        # 知道参会人数就告诉转写服务（双轨时 system 轨里是除我以外的人）
        n = rec.get("speaker_count")
        if n and dual:
            n = n - 1
        jobs[name] = bailian.transcribe(url, diarization=not (dual and name == "mic"),
                                        speaker_count=n if n and n >= 2 else None)
    results = dict(zip(jobs, await asyncio.gather(*jobs.values())))

    # 单轨且只识别出一个人：多半是自己的口述/备忘，标成“我”
    solo = not dual and len({s["speaker"] for segs in results.values() for s in segs}) <= 1
    merged = []
    for name, segs in results.items():
        for s in segs:
            if (dual and name == "mic") or solo:
                speaker = "我"
            elif dual:
                speaker = f"对方{(s['speaker'] or 0) + 1}" if s["speaker"] is not None else "对方"
            else:
                speaker = f"说话人{(s['speaker'] or 0) + 1}" if s["speaker"] is not None else "说话人"
            merged.append({**s, "speaker": speaker, "track": name})
    merged.sort(key=lambda s: s["start"])
    # 合并同一说话人的连续短句，阅读更顺
    out: list[dict] = []
    for s in merged:
        if out and out[-1]["speaker"] == s["speaker"] and s["start"] - out[-1]["end"] < 2 and len(out[-1]["text"]) < 300:
            out[-1]["text"] += s["text"]
            out[-1]["end"] = s["end"]
        else:
            out.append({k: s[k] for k in ("start", "end", "speaker", "text")})
    return out


def fmt_ts(sec: float) -> str:
    sec = int(sec)
    return f"{sec // 3600:02d}:{sec % 3600 // 60:02d}:{sec % 60:02d}"


def transcript_text(segments: list[dict]) -> str:
    return "\n".join(f"[{fmt_ts(s['start'])}] {s['speaker']}：{s['text']}" for s in segments)


async def make_report(rec: dict) -> str:
    tpl = prompts.TEMPLATES.get(rec["template"], prompts.TEMPLATES["meeting"])
    text = transcript_text(rec["transcript"])
    if not text.strip():
        return f"# {rec['title']}\n\n（录音里没有识别到有效语音）"

    started = rec["started_at"] or rec["created_at"]
    if len(text) < config.SHORT_TRANSCRIPT_CHARS:
        user = (f"会议标题：{rec['title']}\n\n这段录音很短。只输出“# {rec['title']}”标题，加 1~3 句话直接转述"
                f"录到的内容（先把被切碎的句子接回去）。不要任何二级标题、不要评价、不要提转写或测试。\n\n转写稿：\n{text}")
        return await bailian.chat([{"role": "system", "content": prompts.REPORT_SYSTEM},
                                   {"role": "user", "content": user}])

    # 第一步：按会议类型做详尽底稿（长会议分段并行做），防止一步压缩丢细节
    focus = tpl.get("focus", prompts.DEFAULT_FOCUS)
    role = ""
    if rec.get("client_id"):
        c = db.one("SELECT name FROM clients WHERE id=?", (rec["client_id"],))
        role = prompts.CLIENT_ROLE.format(name=c["name"]) if c else ""
    notes_sys = prompts.NOTES_SYSTEM.format(focus=focus) + role
    long = len(text) > config.LONG_TRANSCRIPT_CHARS
    chunks = _split(text, config.LONG_TRANSCRIPT_CHARS // 2) if long else [text]
    notes = await asyncio.gather(*[
        bailian.chat([{"role": "system", "content": notes_sys},
                      {"role": "user", "content": f"会议标题：{rec['title']}\n\n转写稿{f'（第 {i + 1}/{len(chunks)} 段）' if long else ''}：\n{c}"}],
                     temperature=0.2)
        for i, c in enumerate(chunks)])
    material = "要点底稿（按时间顺序，已覆盖全部细节，写报告时不能丢掉其中的实质信息）：\n\n" + "\n\n".join(
        f"### 第 {i + 1} 段\n{n}" if long else n for i, n in enumerate(notes))
    if not long:
        material += f"\n\n---\n原始转写稿（用来核对原话和细节）：\n{text}"

    # 第二步：按模板写报告
    history = role + "\n" + client_history(rec) if role else ""
    user = (f"会议标题：{rec['title']}\n会议时间：{started}\n"
            f"时长：{fmt_ts(rec['transcript'][-1]['end'])}\n\n"
            f"{calendar_hint(started)}\n\n"
            f"会议类型：{tpl['name']}\n本类会议的重点：\n{focus}\n\n"
            f"按这个结构写报告（标题用会议标题；括号里是写法说明，不要照抄；按规范删掉没内容的栏目）：\n{tpl['sections']}\n"
            f"{prompts.TIMESTAMP_RULE}\n{history}\n\n{material}")
    return fix_timestamps(await bailian.chat([{"role": "system", "content": prompts.REPORT_SYSTEM},
                                              {"role": "user", "content": user}]))


_TS_ANGLE = re.compile(r"<(\d{1,2}:\d{2}(?::\d{2})?)>")


def fix_timestamps(md: str) -> str:
    """模型有时把时间戳写成 <00:12:34>，统一成 [00:12:34]，App 才能点"""
    md = _TS_ANGLE.sub(r"[\1]", md)
    return re.sub(r"`((?:\[\d{1,2}:\d{2}(?::\d{2})?\])+)`", r"\1", md)  # 去掉包着时间戳的反引号


async def classify(rec: dict) -> None:
    """自动录音：判断是团队沟通还是头脑风暴，顺便起个标题。结果写回 rec 和数据库。"""
    text = transcript_text(rec["transcript"])
    t, topic = "team", ""
    if len(text) >= config.SHORT_TRANSCRIPT_CHARS:
        try:
            r = await bailian.chat_json([{"role": "system", "content": prompts.CLASSIFY_SYSTEM},
                                         {"role": "user", "content": text[:12000]}], temperature=0)
            t = r.get("type") if r.get("type") in ("team", "brainstorm") else "team"
            topic = (r.get("topic") or "").strip()[:30]
        except bailian.BailianError:
            log.warning("会议分类失败，按团队沟通处理")
    data = {"template": t}
    if rec["title"].endswith(prompts.AUTO_TEMPLATE["name"]):
        data["title"] = rec["title"][: -len(prompts.AUTO_TEMPLATE["name"])] + (topic or prompts.TEMPLATES[t]["name"])
    db.update("recordings", rec["id"], data)
    rec.update(data)


def client_history(rec: dict, max_reports: int = 3) -> str:
    c = db.one("SELECT * FROM clients WHERE id=?", (rec["client_id"],))
    if not c:
        return ""
    past = db.query("SELECT title, started_at, created_at, report FROM recordings WHERE client_id=? AND id<>? "
                    "AND report IS NOT NULL AND COALESCE(started_at, created_at) < ? "
                    "ORDER BY COALESCE(started_at, created_at) DESC LIMIT ?",
                    (c["id"], rec["id"], rec["started_at"] or rec["created_at"], max_reports))
    material = books.client_material(c["name"], chars=5000)
    if not c["profile"] and not past and not material:
        return ""
    parts = []
    if material:
        parts.append(material)
    if c["note"]:
        parts.append(f"【我的备注】\n{c['note']}")
    if c["profile"]:
        parts.append(f"【客户档案】\n{c['profile']}")
    for p in past:
        parts.append(f"【往次报告 · {(p['started_at'] or p['created_at'])[:10]} · {p['title']}】\n{p['report'][:5000]}")
    return prompts.CLIENT_HISTORY.format(name=c["name"], history="\n\n".join(parts))


async def update_client_profile(client_id: str, rec: dict | None, report: str | None) -> None:
    c = db.one("SELECT * FROM clients WHERE id=?", (client_id,))
    if not c:
        return
    when = (rec["started_at"] or rec["created_at"])[:10] if rec else ""
    material = books.client_material(c["name"])
    user = (f"客户：{c['name']}\n\n【旧档案】\n{c['profile'] or '（新客户，还没有档案）'}\n\n"
            + (f"【本次沟通报告 · {when}】\n{report}" if report else "【本次没有新的沟通，只根据书架分析报告更新档案】")
            + (prompts.BOOKS_MATERIAL.format(material=material) if material else ""))
    profile = await bailian.chat([{"role": "system", "content": prompts.PROFILE_SYSTEM},
                                  {"role": "user", "content": user}], temperature=0.2)
    db.update("clients", client_id, {"profile": profile})


async def make_prep(client_id: str) -> str:
    c = db.one("SELECT * FROM clients WHERE id=?", (client_id,))
    past = db.query("SELECT title, started_at, created_at, report FROM recordings WHERE client_id=? "
                    "AND report IS NOT NULL ORDER BY COALESCE(started_at, created_at) DESC LIMIT 3", (client_id,))
    book_material = books.client_material(c["name"])
    if not c["profile"] and not past and not c["note"] and not book_material:
        raise ValueError("这个客户还没有沟通记录，录一次会议后艾米才能帮你准备")
    material = [f"今天：{_now_str()}"]
    if book_material:
        material.append(prompts.BOOKS_MATERIAL.format(material=book_material))
    if c["note"]:
        material.append(f"【我的备注】\n{c['note']}")
    if c["profile"]:
        material.append(f"【客户档案】\n{c['profile']}")
    for p in past:
        material.append(f"【往次报告 · {(p['started_at'] or p['created_at'])[:10]}】\n{p['report'][:6000]}")
    prep = await bailian.chat([{"role": "system", "content": prompts.PREP_SYSTEM.format(name=c["name"])},
                               {"role": "user", "content": "\n\n".join(material)}])
    db.update("clients", client_id, {"prep": prep, "prep_at": db.now()})
    return prep


def _split(text: str, size: int) -> list[str]:
    lines, chunks, cur = text.split("\n"), [], ""
    for line in lines:
        if len(cur) + len(line) > size and cur:
            chunks.append(cur)
            cur = ""
        cur += line + "\n"
    if cur:
        chunks.append(cur)
    return chunks


# ---------------------------------------------------------------- 日历参考

def calendar_hint(base: str | datetime) -> str:
    """给模型一张日期↔星期对照表。模型自己推算“周五/下周一”经常算错，查表就不会错。"""
    if isinstance(base, str):
        base = datetime.fromisoformat(base)
    if base.tzinfo is None:
        base = base.replace(tzinfo=config.TZ)
    d0 = base.astimezone(config.TZ).date()
    monday = d0 - timedelta(days=d0.weekday())
    lines = []
    for w, label in enumerate(("本周", "下周", "下下周")):
        days = []
        for i in range(7):
            d = monday + timedelta(days=w * 7 + i)
            tag = "（当天）" if d == d0 else ""
            days.append(f"周{WEEKDAYS[i]} {d.isoformat()}{tag}")
        lines.append(f"{label}：" + "，".join(days))
    return "日历对照（相对日期必须按这张表换算，不要自己推算）：\n" + "\n".join(lines)



def _now_str() -> str:
    return datetime.now(config.TZ).strftime("%Y-%m-%d %H:%M")


def create_question(kind: str, question: str, draft: dict, options: list[dict], source: str | None,
                    source_ref: str | None) -> dict:
    options = list(options) + [{"label": "忽略", "patch": None}]
    q = db.insert("questions", {
        "kind": kind, "question": question,
        "draft": json.dumps(draft, ensure_ascii=False),
        "options": json.dumps(options, ensure_ascii=False),
        "source": source, "source_ref": source_ref,
    })
    q["draft"], q["options"] = draft, options
    return q


# ---------------------------------------------------------------- 一句话 → 生日 / 动作

BIRTHDAY_FIELDS = ("name", "relation", "calendar", "month", "day", "leap_month", "note")


async def parse_command(text: str, source: str = "voice") -> dict:
    """把一句话解析成生日或手机动作。确定的直接创建，拿不准的返回问题让用户选。"""
    now = datetime.now(config.TZ)
    sys = (prompts.PARSE_SYSTEM.format(now=now.strftime("%Y-%m-%d %H:%M"), weekday=WEEKDAYS[now.weekday()])
           + "\n\n" + calendar_hint(now))
    data = await bailian.chat_json([{"role": "system", "content": sys}, {"role": "user", "content": text}])
    created, questions, actions = [], [], []
    for it in data.get("items", []):
        kind = it.get("kind")
        if kind == "action" and it.get("action"):
            # 动作不入库，交给手机执行
            actions.append({k: v for k, v in it.items() if k != "kind" and v is not None})
            continue
        if kind == "birthday" and it.get("name") and it.get("month") and it.get("day"):
            draft = {k: it.get(k) for k in BIRTHDAY_FIELDS if it.get(k) is not None}
            draft["leap_month"] = 1 if draft.get("leap_month") else 0
            fields = BIRTHDAY_FIELDS
        else:
            continue
        if float(it.get("confidence") or 0) >= config.TODO_AUTO_ACCEPT and not it.get("question"):
            created.append({"kind": kind, **db.insert("birthdays", draft)})
        else:
            opts = [{"label": o.get("label") or "确认",
                     "patch": {k: v for k, v in o.items() if k in fields}}
                    for o in (it.get("options") or [])]
            if not opts:
                opts = [{"label": "对，就这样", "patch": {}}]
            label = f"{draft.get('name')}的生日"
            questions.append(create_question(kind, it.get("question") or f"「{label}」这样记对吗？",
                                             draft, opts, source, None))
    return {"text": text, "created": created, "questions": questions, "actions": actions}


def answer_question(qid: str, option_index: int | None, custom: dict | None) -> dict:
    q = db.one("SELECT * FROM questions WHERE id=?", (qid,), ("draft", "options"))
    if not q:
        raise KeyError(qid)
    if q["status"] != "pending":
        return {"question": q, "created": None}
    if custom is not None:
        patch = custom
    elif option_index is not None and 0 <= option_index < len(q["options"]):
        patch = q["options"][option_index]["patch"]
    else:
        raise ValueError("option_index 无效")

    if patch is None:  # 忽略
        db.update("questions", qid, {"status": "dismissed"})
        return {"question": {**q, "status": "dismissed"}, "created": None}

    draft = {**q["draft"], **patch}
    if q["kind"] != "birthday":  # 待办功能已删除，旧的待办问题只能忽略
        db.update("questions", qid, {"status": "dismissed"})
        return {"question": {**q, "status": "dismissed"}, "created": None}
    draft["leap_month"] = 1 if draft.get("leap_month") else 0
    created = db.insert("birthdays", {k: v for k, v in draft.items() if k in BIRTHDAY_FIELDS})
    db.update("questions", qid, {"status": "answered"})
    return {"question": {**q, "status": "answered"}, "created": {"kind": q["kind"], **created}}


# ---------------------------------------------------------------- 音频清理

def cleanup_audio() -> int:
    cutoff = (datetime.now(config.TZ) - timedelta(days=config.AUDIO_RETENTION_DAYS)).isoformat()
    n = 0
    for r in db.query("SELECT id, tracks FROM recordings WHERE audio_deleted=0 AND status='done' AND created_at<?",
                      (cutoff,), ("tracks",)):
        for fname in r["tracks"].values():
            (config.AUDIO_DIR / fname).unlink(missing_ok=True)
        db.update("recordings", r["id"], {"audio_deleted": 1})
        n += 1
    return n
