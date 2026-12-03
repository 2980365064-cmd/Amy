"""艾米后端 API。"""
import asyncio
import calendar as _cal
import hashlib
import hmac
import json
import logging
import mimetypes
import re
from contextlib import asynccontextmanager
from datetime import datetime
from pathlib import Path
from typing import Literal

from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, Query, UploadFile
from fastapi.responses import FileResponse, HTMLResponse
from pydantic import BaseModel, field_validator

from . import bailian, books, claude_bridge, config, dates, db, filearchive, files_view, knowledge, pipeline, prompts

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
log = logging.getLogger("amy")

AUDIO_EXT = {".m4a", ".mp3", ".wav", ".aac", ".ogg", ".opus", ".flac", ".webm", ".amr", ".mp4"}
TEXT_EXT = {".md", ".txt", ".html", ".htm", ".csv", ".json"}
MAX_UPLOAD = 2 * 1024 ** 3


async def _daily_cleanup():
    while True:
        try:
            n = pipeline.cleanup_audio()
            if n:
                log.info("清理过期音频 %d 条", n)
        except Exception:  # noqa: BLE001
            log.exception("清理音频失败")
        await asyncio.sleep(24 * 3600)


@asynccontextmanager
async def lifespan(_app: FastAPI):
    if not config.TOKEN:
        raise RuntimeError("必须设置 AMY_TOKEN")
    db.init()
    _fix_files()
    claude_bridge.init()
    tasks = [asyncio.create_task(pipeline.worker()), asyncio.create_task(_daily_cleanup())]
    yield
    for t in tasks:
        t.cancel()


app = FastAPI(title="Amy", lifespan=lifespan)


def auth(authorization: str = Header("")):
    token = authorization.removeprefix("Bearer ").strip()
    if not token or not hmac.compare_digest(token.encode(), config.TOKEN.encode()):
        raise HTTPException(401, "未授权")


api = Depends(auth)
app.include_router(claude_bridge.router, prefix="/api/claude", dependencies=[api])


def norm_time(v: str | None) -> str | None:
    """统一成带时区的 ISO 时间；没有时区的按北京时间。"""
    if v in (None, ""):
        return None
    t = datetime.fromisoformat(v.replace("Z", "+00:00"))
    if t.tzinfo is None:
        t = t.replace(tzinfo=config.TZ)
    return t.astimezone(config.TZ).isoformat(timespec="seconds")


async def save_upload(up: UploadFile, dest: Path) -> tuple[int, str]:
    h, size = hashlib.sha256(), 0
    with dest.open("wb") as f:
        while chunk := await up.read(1024 * 1024):
            size += len(chunk)
            if size > MAX_UPLOAD:
                f.close()
                dest.unlink(missing_ok=True)
                raise HTTPException(413, "文件太大")
            h.update(chunk)
            f.write(chunk)
    return size, h.hexdigest()


def _ext(name: str | None, allowed: set[str] | None = None, default: str = "") -> str:
    ext = Path(name or "").suffix.lower()
    if allowed is not None and ext not in allowed:
        return default
    return ext if re.fullmatch(r"\.[a-z0-9]{1,8}", ext or "") else default


@app.get("/health")
def health():
    return {"ok": True, "time": db.now()}


# ================================================================ 录音

@app.get("/api/templates", dependencies=[api])
def list_templates():
    return [prompts.AUTO_TEMPLATE] + [{"id": k, "name": v["name"]} for k, v in prompts.TEMPLATES.items()]


def _valid_template(t: str) -> bool:
    return t == "auto" or t in prompts.TEMPLATES


@app.post("/api/recordings", dependencies=[api])
async def create_recording(
    title: str = Form(...),
    template: str = Form("meeting"),
    source: str = Form("mac"),
    started_at: str | None = Form(None),
    duration_sec: float | None = Form(None),
    client_id: str | None = Form(None),
    speaker_count: int | None = Form(None),
    mic: UploadFile = File(...),
    system: UploadFile | None = File(None),
):
    if client_id:
        _client_or_404(client_id)
        template = "client"  # 客户会议固定用客户沟通模板
    if not _valid_template(template):
        raise HTTPException(400, "未知模板")
    rec_id = db.new_id()
    tracks = {}
    for name, up in (("mic", mic), ("system", system)):
        if up is None:
            continue
        fname = f"{rec_id}_{name}{_ext(up.filename, AUDIO_EXT, '.m4a')}"
        await save_upload(up, config.AUDIO_DIR / fname)
        tracks[name] = fname
    rec = db.insert("recordings", {
        "id": rec_id, "title": title.strip() or "未命名录音", "template": template,
        "mode": "dual" if "system" in tracks else "mic", "source": source,
        "started_at": norm_time(started_at), "duration_sec": duration_sec,
        "tracks": json.dumps(tracks), "client_id": client_id or None,
        "speaker_count": speaker_count if speaker_count and 2 <= speaker_count <= 20 else None,
    })
    pipeline.enqueue(rec_id)
    return pipeline.get_recording(rec["id"])


@app.get("/api/recordings", dependencies=[api])
def list_recordings(limit: int = 50, offset: int = 0):
    return db.query("SELECT r.id,r.title,r.template,r.mode,r.source,r.started_at,r.duration_sec,r.status,r.error,"
                    "r.client_id,c.name AS client_name,r.created_at,r.updated_at "
                    "FROM recordings r LEFT JOIN clients c ON c.id=r.client_id "
                    "ORDER BY r.created_at DESC LIMIT ? OFFSET ?", (limit, offset))


def _rec_or_404(rec_id: str) -> dict:
    rec = pipeline.get_recording(rec_id)
    if not rec:
        raise HTTPException(404, "录音不存在")
    return rec


@app.get("/api/recordings/{rec_id}", dependencies=[api])
def get_recording(rec_id: str):
    rec = _rec_or_404(rec_id)
    c = db.one("SELECT name FROM clients WHERE id=? AND deleted=0", (rec["client_id"],)) if rec.get("client_id") else None
    rec["client_name"] = c["name"] if c else None
    return rec


class RecordingPatch(BaseModel):
    title: str | None = None
    template: str | None = None
    report: str | None = None
    client_id: str | None = None  # 传空字符串表示移出客户档案


async def _merge_into_profile(cid: str, rec: dict) -> None:
    try:
        await pipeline.update_client_profile(cid, rec, rec["report"])
    except Exception:  # noqa: BLE001
        logging.getLogger(__name__).exception("归档后更新客户档案失败 %s", cid)


@app.patch("/api/recordings/{rec_id}", dependencies=[api])
async def patch_recording(rec_id: str, body: RecordingPatch):
    old = _rec_or_404(rec_id)
    data = body.model_dump(exclude_none=True)
    if "template" in data and not _valid_template(data["template"]):
        raise HTTPException(400, "未知模板")
    if "client_id" in data:
        if data["client_id"]:
            _client_or_404(data["client_id"])
        else:
            data["client_id"] = None
    db.update("recordings", rec_id, data)
    rec = _rec_or_404(rec_id)
    # 已出报告的录音新归到某客户：把这次沟通并进客户档案（后台跑，不卡界面）
    cid = data.get("client_id")
    if cid and cid != old.get("client_id") and rec.get("report") and rec["status"] == "done":
        asyncio.create_task(_merge_into_profile(cid, rec))
    return rec


class Regenerate(BaseModel):
    template: str | None = None
    retranscribe: bool = False
    speaker_count: int | None = None  # 重新转写时指定参会人数，0 表示自动


@app.post("/api/recordings/{rec_id}/regenerate", dependencies=[api])
async def regenerate(rec_id: str, body: Regenerate):
    rec = _rec_or_404(rec_id)
    if rec["status"] in ("transcribing", "summarizing"):
        raise HTTPException(409, "正在处理中")
    if body.template:
        if not _valid_template(body.template):
            raise HTTPException(400, "未知模板")
        db.update("recordings", rec_id, {"template": body.template})
    if body.retranscribe:
        if rec["audio_deleted"]:
            raise HTTPException(410, "原始音频已过期删除，无法重新转写")
        data = {"transcript": None}
        if body.speaker_count is not None:
            data["speaker_count"] = body.speaker_count if 2 <= body.speaker_count <= 20 else None
        db.update("recordings", rec_id, data)
    db.update("recordings", rec_id, {"status": "uploaded", "error": None})
    pipeline.enqueue(rec_id)
    return {"ok": True}


@app.delete("/api/recordings/{rec_id}", dependencies=[api])
def delete_recording(rec_id: str):
    rec = _rec_or_404(rec_id)
    for fname in rec["tracks"].values():
        (config.AUDIO_DIR / fname).unlink(missing_ok=True)
    db.execute("DELETE FROM recordings WHERE id=?", (rec_id,))
    return {"ok": True}


@app.get("/api/recordings/{rec_id}/audio/{track}", dependencies=[api])
def download_audio(rec_id: str, track: str):
    return _audio_response(_rec_or_404(rec_id), track)


@app.get("/public/audio/{rec_id}/{track}")
def public_audio(rec_id: str, track: str, exp: int, sig: str):
    """给百炼转写服务拉取音频用的限时签名链接。"""
    if not pipeline.verify(rec_id, track, exp, sig):
        raise HTTPException(403, "链接无效或已过期")
    return _audio_response(_rec_or_404(rec_id), track)


def _audio_response(rec: dict, track: str):
    fname = rec["tracks"].get(track)
    path = config.AUDIO_DIR / fname if fname else None
    if not path or not path.exists():
        raise HTTPException(404, "音频不存在或已过期删除")
    return FileResponse(path, media_type=mimetypes.guess_type(path.name)[0] or "application/octet-stream")


# ================================================================ 客户档案

def _client_or_404(cid: str) -> dict:
    c = db.one("SELECT * FROM clients WHERE id=? AND deleted=0", (cid,))
    if not c:
        raise HTTPException(404, "客户不存在")
    return c


class ClientIn(BaseModel):
    name: str | None = None
    note: str | None = None
    profile: str | None = None


@app.get("/api/clients", dependencies=[api])
def list_clients():
    return db.query(
        "SELECT c.id, c.name, c.note, c.created_at, c.updated_at, COUNT(r.id) AS meetings, "
        "MAX(COALESCE(r.started_at, r.created_at)) AS last_meeting "
        "FROM clients c LEFT JOIN recordings r ON r.client_id=c.id WHERE c.deleted=0 "
        "GROUP BY c.id ORDER BY COALESCE(MAX(COALESCE(r.started_at, r.created_at)), c.created_at) DESC")


@app.post("/api/clients", dependencies=[api])
def create_client(body: ClientIn):
    name = (body.name or "").strip()
    if not name:
        raise HTTPException(400, "客户名字不能为空")
    if db.one("SELECT id FROM clients WHERE name=? AND deleted=0", (name,)):
        raise HTTPException(409, f"已经有叫「{name}」的客户了")
    return db.insert("clients", {"name": name, "note": (body.note or "").strip()})


@app.get("/api/clients/{cid}", dependencies=[api])
def get_client(cid: str):
    c = _client_or_404(cid)
    c["recordings"] = db.query(
        "SELECT id,title,template,mode,started_at,duration_sec,status,created_at FROM recordings "
        "WHERE client_id=? ORDER BY COALESCE(started_at, created_at) DESC", (cid,))
    c["books"] = [d.brief() for d in books.docs_for_client(c["name"])]
    published = (config.DATA_DIR / "shelf" / books.AMY_BOOK / "docs" / f"c-{cid}.md").exists()
    c["published_url"] = f"{config.BOOKS_PUBLIC_BASE}/{books.AMY_BOOK}/c-{cid}.html" if published else None
    return c


@app.patch("/api/clients/{cid}", dependencies=[api])
def patch_client(cid: str, body: ClientIn):
    _client_or_404(cid)
    data = body.model_dump(exclude_none=True)
    if "name" in data:
        data["name"] = data["name"].strip()
        if not data["name"]:
            raise HTTPException(400, "客户名字不能为空")
    db.update("clients", cid, data)
    return get_client(cid)


@app.delete("/api/clients/{cid}", dependencies=[api])
async def delete_client(cid: str):
    """软删除客户；录音保留，只是不再归档到这个客户。发布到书架的纪要一并撤下。"""
    _client_or_404(cid)
    db.update("clients", cid, {"deleted": 1})
    db.execute("UPDATE recordings SET client_id=NULL WHERE client_id=?", (cid,))
    try:
        await books.unpublish_client(cid)
    except Exception:  # noqa: BLE001
        log.exception("撤下书架纪要失败")
    return {"ok": True}


@app.post("/api/clients/{cid}/sync-books", dependencies=[api])
async def client_sync_books(cid: str):
    """把书架上这个客户的分析报告要点合并进客户档案"""
    c = _client_or_404(cid)
    if not books.docs_for_client(c["name"]):
        raise HTTPException(400, "书架上没有这个客户的分析报告")
    await pipeline.update_client_profile(cid, None, None)
    return get_client(cid)


@app.post("/api/clients/{cid}/publish", dependencies=[api])
async def client_publish(cid: str):
    _client_or_404(cid)
    try:
        url = await books.publish_client(cid)
    except ValueError as e:
        raise HTTPException(400, str(e))
    except RuntimeError as e:
        raise HTTPException(500, str(e))
    return {"url": url}


@app.delete("/api/clients/{cid}/publish", dependencies=[api])
async def client_unpublish(cid: str):
    _client_or_404(cid)
    await books.unpublish_client(cid)
    return {"ok": True}


# ================================================================ 书架

@app.get("/api/books", dependencies=[api])
def list_books():
    return [d.brief() for d in books.all_docs()]


@app.get("/api/books/doc", dependencies=[api])
def get_book_doc(path: str):
    d = books.get_doc(path)
    if not d:
        raise HTTPException(404, "文章不存在")
    return {**d.brief(), "body": d.body}


@app.get("/api/books/asset", dependencies=[api])
def get_book_asset(path: str, rel: str):
    p = books.asset_path(path, rel)
    if not p:
        raise HTTPException(404, "图片不存在")
    return FileResponse(p, media_type=mimetypes.guess_type(p.name)[0] or "application/octet-stream")


class BooksAsk(BaseModel):
    question: str


@app.post("/api/books/ask", dependencies=[api])
async def books_ask(body: BooksAsk):
    if not body.question.strip():
        raise HTTPException(400, "问题不能为空")
    return await books.ask(body.question.strip())


class KnowledgeAsk(BaseModel):
    question: str
    history: list[dict] = []     # [{q, a}] 最近几轮，用来理解追问


@app.post("/api/ask", dependencies=[api])
async def ask_all(body: KnowledgeAsk):
    if not body.question.strip():
        raise HTTPException(400, "问题不能为空")
    return await knowledge.ask(body.question.strip(), body.history)


@app.get("/api/ask/stats", dependencies=[api])
def ask_stats():
    return knowledge.stats()


@app.post("/api/clients/{cid}/prep", dependencies=[api])
async def client_prep(cid: str):
    _client_or_404(cid)
    try:
        prep = await pipeline.make_prep(cid)
    except ValueError as e:
        raise HTTPException(400, str(e))
    return {"prep": prep, "prep_at": db.now()}


# ================================================================ 语音/文字 → 生日、动作

class TextIn(BaseModel):
    text: str


@app.post("/api/assistant/parse", dependencies=[api])
async def parse_text(body: TextIn):
    if not body.text.strip():
        raise HTTPException(400, "内容为空")
    return await pipeline.parse_command(body.text.strip(), source="manual")


@app.post("/api/assistant/voice", dependencies=[api])
async def parse_voice(audio: UploadFile = File(...)):
    tmp = config.AUDIO_DIR / f"voice_{db.new_id()}{_ext(audio.filename, AUDIO_EXT, '.m4a')}"
    try:
        size, _ = await save_upload(audio, tmp)
        if size > 10 * 1024 ** 2:
            raise HTTPException(413, "语音太长，请控制在 1 分钟以内")
        try:
            text = await bailian.recognize_short(tmp)
        except bailian.BailianError as e:
            raise HTTPException(502, str(e))
    finally:
        tmp.unlink(missing_ok=True)
    if not text:
        return {"text": "", "created": [], "questions": []}
    return await pipeline.parse_command(text, source="voice")


@app.post("/api/assistant/transcribe", dependencies=[api])
async def transcribe_voice(audio: UploadFile = File(...)):
    """只转文字（悬浮窗语音问 Claude 用）"""
    tmp = config.AUDIO_DIR / f"voice_{db.new_id()}{_ext(audio.filename, AUDIO_EXT, '.m4a')}"
    try:
        size, _ = await save_upload(audio, tmp)
        if size > 10 * 1024 ** 2:
            raise HTTPException(413, "语音太长，请控制在 1 分钟以内")
        try:
            text = await bailian.recognize_short(tmp)
        except bailian.BailianError as e:
            raise HTTPException(502, str(e))
    finally:
        tmp.unlink(missing_ok=True)
    return {"text": text or ""}


# ================================================================ 花费

@app.get("/api/usage", dependencies=[api])
def usage():
    """艾米调用百炼的估算花费：今天、本月、上月，以及本月按用途分。"""
    today = db.now()[:10]
    month = today[:7]
    y, m = int(month[:4]), int(month[5:])
    last = f"{y - 1}-12" if m == 1 else f"{y}-{m - 1:02d}"

    def total(where: str, arg: str) -> float:
        return round(db.one(f"SELECT COALESCE(SUM(cost),0) AS c FROM usage WHERE {where}", (arg,))["c"], 2)

    rows = db.query("SELECT model, SUM(calls) AS calls, SUM(seconds) AS seconds, SUM(cost) AS cost "
                    "FROM usage WHERE day LIKE ? GROUP BY model ORDER BY cost DESC", (month + "%",))
    return {
        "today": total("day=?", today),
        "month": total("day LIKE ?", month + "%"),
        "last_month": total("day LIKE ?", last + "%"),
        "items": [{"name": bailian.MODEL_NAMES.get(r["model"], r["model"]), "model": r["model"],
                   "calls": r["calls"], "minutes": round(r["seconds"] / 60, 1), "cost": round(r["cost"], 2)}
                  for r in rows],
    }


# ================================================================ 待你确认

@app.get("/api/questions", dependencies=[api])
def list_questions(status: str = "pending"):
    return db.query("SELECT * FROM questions WHERE status=? AND kind<>'todo' ORDER BY created_at DESC", (status,),
                    ("draft", "options"))


class Answer(BaseModel):
    option_index: int | None = None
    custom: dict | None = None  # 用户自己改过的字段，如 {"due_at": "..."}

    @field_validator("custom")
    @classmethod
    def _c(cls, v):
        if v:
            for k in ("due_at", "remind_at"):
                if v.get(k):
                    v[k] = norm_time(v[k])
        return v


@app.post("/api/questions/{qid}/answer", dependencies=[api])
def answer(qid: str, body: Answer):
    try:
        return pipeline.answer_question(qid, body.option_index, body.custom)
    except KeyError:
        raise HTTPException(404, "问题不存在")
    except ValueError as e:
        raise HTTPException(400, str(e))


# ================================================================ 生日

class BirthdayIn(BaseModel):
    name: str | None = None
    relation: str | None = None
    calendar: Literal["solar", "lunar"] | None = None
    month: int | None = None
    day: int | None = None
    leap_month: bool | None = None
    birth_year: int | None = None
    note: str | None = None
    remind_days: list[int] | None = None


def _bday_data(body: BirthdayIn) -> dict:
    data = body.model_dump(exclude_unset=True)
    if "leap_month" in data:
        data["leap_month"] = 1 if data["leap_month"] else 0
    if "remind_days" in data:
        data["remind_days"] = json.dumps(sorted(set(data["remind_days"] or []), reverse=True))
    return data


def _bday(bid: str) -> dict:
    b = db.one("SELECT * FROM birthdays WHERE id=? AND deleted=0", (bid,), ("remind_days",))
    if not b:
        raise HTTPException(404, "生日不存在")
    return dates.enrich_birthday(b)


def _validate_bday(b: dict):
    _check_range(b)
    try:
        dates.next_birthday({"calendar": b.get("calendar", "solar"), "month": b["month"], "day": b["day"],
                             "leap_month": b.get("leap_month", 0)})
    except (ValueError, KeyError) as e:
        raise HTTPException(400, f"日期无效: {e}")


def _check_range(b: dict):
    max_day = 30 if b.get("calendar") == "lunar" else _cal.monthrange(2000, b["month"])[1] if 1 <= b["month"] <= 12 else 0
    if not (1 <= b["month"] <= 12 and 1 <= b["day"] <= max_day):
        raise HTTPException(400, "日期无效")


@app.get("/api/birthdays", dependencies=[api])
def list_birthdays(updated_since: str | None = None):
    if updated_since:
        rows = db.query("SELECT * FROM birthdays WHERE updated_at>?", (norm_time(updated_since),), ("remind_days",))
    else:
        rows = db.query("SELECT * FROM birthdays WHERE deleted=0", (), ("remind_days",))
    out = [r if r["deleted"] else dates.enrich_birthday(r) for r in rows]
    return sorted(out, key=lambda b: b.get("days_left", 9999))


@app.post("/api/birthdays", dependencies=[api])
def create_birthday(body: BirthdayIn):
    data = _bday_data(body)
    if not data.get("name") or not data.get("month") or not data.get("day"):
        raise HTTPException(400, "缺少姓名或日期")
    _validate_bday(data)
    return _bday(db.insert("birthdays", data)["id"])


@app.patch("/api/birthdays/{bid}", dependencies=[api])
def patch_birthday(bid: str, body: BirthdayIn):
    cur = _bday(bid)
    data = _bday_data(body)
    _validate_bday({**cur, **data})
    db.update("birthdays", bid, data)
    return _bday(bid)


@app.delete("/api/birthdays/{bid}", dependencies=[api])
def delete_birthday(bid: str):
    _bday(bid)
    db.update("birthdays", bid, {"deleted": 1})
    return {"ok": True}


# ================================================================ Claude 文件归档

def _html_title(fname: str | None) -> str | None:
    if not fname or _ext(fname) not in (".html", ".htm"):
        return None
    try:
        return files_view.html_title(files_view.read_text(config.FILES_DIR / fname))
    except OSError:
        return None


def _better_title(title: str | None, fname: str | None, original_path: str | None) -> str | None:
    """Artifact 的本地文件名常是 report/think 这种，网页里的 <title> 才是真名"""
    stem = Path(original_path or "").stem
    if not title or title == stem or title == Path(original_path or "").name:
        return _html_title(fname) or title
    return title


def _fix_files() -> None:
    """老数据修正：HTML 标题换成网页标题；同一个 Artifact 多次发布只留最新一版"""
    for f in db.query("SELECT * FROM files WHERE deleted=0 AND filename IS NOT NULL"):
        t = _better_title(f["title"], f["filename"], f["original_path"])
        if t and t != f["title"]:
            db.update("files", f["id"], {"title": t})
    seen = set()
    for f in db.query("SELECT id, origin_url FROM files WHERE deleted=0 AND source='artifact' AND origin_url IS NOT NULL "
                      "ORDER BY created_at DESC"):
        if f["origin_url"] in seen:
            db.update("files", f["id"], {"deleted": 1})
        seen.add(f["origin_url"])


_CLIENT_SUFFIX = re.compile(r"(股份有限公司|有限责任公司|有限公司|集团|公司|科技|技术|网络|信息|养车)$")
_text_cache: dict[str, str] = {}


def _file_text(f: dict) -> str:
    """标题 + 正文前 2 万字，按内容哈希缓存"""
    key = f["sha256"] or f["id"]
    if key not in _text_cache:
        body = ""
        if f["filename"]:
            try:
                body = files_view.to_markdown(config.FILES_DIR / f["filename"])[:20000]
            except Exception:  # noqa: BLE001
                pass
        _text_cache[key] = body
    return f["title"] + "\n" + _text_cache[key]


def _suggest_client(f: dict, clients: list[dict]) -> dict | None:
    """标题里出现客户名优先；否则看正文里谁出现得最多。「银雁科技」也认「银雁」"""
    if f.get("client_id") or not clients:
        return None
    dismissed = set((f.get("suggest_dismissed") or "").split(","))
    best, best_score = None, 0
    text = None
    for c in clients:
        if c["id"] in dismissed:
            continue
        names = {c["name"]}
        short = _CLIENT_SUFFIX.sub("", c["name"])
        if len(short) >= 2:
            names.add(short)
        if any(n in f["title"] for n in names):
            score = 1000
        else:
            text = text if text is not None else _file_text(f)
            score = max(text.count(n) for n in names)
            if score < 2:  # 正文里只提了一次，可能只是顺带
                continue
        if score > best_score:
            best, best_score = c, score
    return {"id": best["id"], "name": best["name"]} if best else None


def _file_out(f: dict, clients: list[dict] | None = None) -> dict:
    if clients is None:
        clients = db.query("SELECT id, name FROM clients WHERE deleted=0")
    names = {c["id"]: c["name"] for c in clients}
    shelf_url = (f"{config.BOOKS_PUBLIC_BASE}/reports/amy-{f['id']}.html"
                 if f.get("client_id") and f.get("shelf_state") == "published" else None)
    f = {k: v for k, v in f.items() if k != "content"}   # 正文很长，列表里不带
    return {**f, "client_name": names.get(f.get("client_id")), "shelf_url": shelf_url,
            "versions": filearchive.version_count(f["id"]) + 1,
            "suggest_client": _suggest_client(f, clients)}


def _no_content(f: dict) -> dict:
    return {k: v for k, v in f.items() if k != "content"}


@app.post("/api/files", dependencies=[api])
async def upload_file(
    source: Literal["claude_code", "claude_web", "artifact", "manual"] = Form(...),
    file: UploadFile | None = File(None),
    title: str | None = Form(None),
    original_path: str | None = Form(None),
    origin_url: str | None = Form(None),
    project: str | None = Form(None),
):
    if file is None and not origin_url:
        raise HTTPException(400, "需要文件或链接")
    fid = db.new_id()
    data = {"id": fid, "source": source, "original_path": original_path, "origin_url": origin_url,
            "project": project}
    if file is not None:
        fname = f"{fid}{_ext(file.filename)}"
        dest = config.FILES_DIR / fname
        size, sha = await save_upload(file, dest)
        dup = db.one("SELECT * FROM files WHERE sha256=?", (sha,))
        if dup:  # 同样内容已归档过：补上新信息（比如同一个文件后来发布成了 Artifact）
            dest.unlink(missing_ok=True)
            patch = {"deleted": 0} if dup["deleted"] else {}
            if origin_url and not dup["origin_url"]:
                patch["origin_url"] = origin_url
            if source == "artifact" and dup["source"] != "artifact":
                patch["source"] = "artifact"
            db.update("files", dup["id"], patch)
            return {**_no_content(db.one("SELECT * FROM files WHERE id=?", (dup["id"],))), "duplicate": True}
        new_title = _better_title(title or Path(file.filename or fname).name, fname, original_path)
        file_data = dict(filename=fname, size=size, sha256=sha, content=filearchive.extract_content(fname),
                         mime=file.content_type or mimetypes.guess_type(file.filename or "")[0], title=new_title)
        # 同一份文件改了又存：同一个 Artifact 链接，或同一个本机路径 → 更新原记录，旧内容进版本历史
        prev = None
        if origin_url:
            prev = db.one("SELECT * FROM files WHERE origin_url=? AND deleted=0 ORDER BY created_at DESC", (origin_url,))
        if not prev and original_path:
            prev = db.one("SELECT * FROM files WHERE original_path=? AND deleted=0 AND filename IS NOT NULL "
                          "ORDER BY updated_at DESC", (original_path,))
        if prev:
            filearchive.push_version(prev)
            db.update("files", prev["id"], {**file_data, "source": source, "original_path": original_path or prev["original_path"],
                                            "origin_url": origin_url or prev["origin_url"],
                                            **({"shelf_state": "pending"} if prev["client_id"] else {})})
            return {**_no_content(db.one("SELECT * FROM files WHERE id=?", (prev["id"],))), "updated": True,
                    "versions": filearchive.version_count(prev["id"]) + 1}
        data.update(file_data)
    else:
        dup = db.one("SELECT * FROM files WHERE origin_url=? AND deleted=0", (origin_url,))
        if dup:
            return {**dup, "duplicate": True}
        data["title"] = title or origin_url
    return _no_content(db.one("SELECT * FROM files WHERE id=?", (db.insert("files", data)["id"],)))


@app.get("/api/files", dependencies=[api])
def list_files(source: str | None = None, q: str | None = None, client_id: str | None = None,
               project: str | None = None, limit: int = 100, offset: int = 0):
    sql, args = "SELECT * FROM files WHERE deleted=0", []
    if source:
        sql += " AND source=?"
        args.append(source)
    if client_id:
        sql += " AND client_id=?"
        args.append(client_id)
    if project:
        sql += " AND COALESCE(project, '')=?"
        args.append("" if project == "-" else project)   # "-" = 没有项目的
    terms = q.split() if q else []
    if terms:
        # 第一次全文搜索时，把还没抽取正文的文件补抽出来（之后上传时已经抽好）
        for f in db.query("SELECT id, filename, content FROM files WHERE deleted=0 AND content IS NULL "
                          "AND filename IS NOT NULL"):
            filearchive.ensure_content(f)
        for t in terms:   # 每个词都要出现（标题 / 路径 / 项目 / 正文任一处）
            sql += " AND (title LIKE ? OR original_path LIKE ? OR project LIKE ? OR content LIKE ?)"
            args += [f"%{t}%"] * 4
    sql += " ORDER BY updated_at DESC LIMIT ? OFFSET ?"
    clients = db.query("SELECT id, name FROM clients WHERE deleted=0")
    rows = db.query(sql, (*args, limit, offset))
    out = []
    for f in rows:
        o = _file_out(f, clients)
        if terms and not any(t.lower() in (f["title"] or "").lower() for t in terms):
            o["snippet"] = filearchive.snippet(f.get("content") or "", terms)   # 标题没命中，说明是正文命中
        out.append(o)
    return out


@app.get("/api/files/projects", dependencies=[api])
def file_projects():
    """按项目浏览：每个项目有几份文件、最近什么时候动过"""
    return db.query("SELECT COALESCE(project, '') AS project, COUNT(*) AS count, MAX(updated_at) AS last_at "
                    "FROM files WHERE deleted=0 GROUP BY COALESCE(project, '') ORDER BY last_at DESC")


@app.post("/api/files/merge-versions", dependencies=[api])
def merge_file_versions():
    """把老数据里“同一路径多条记录”并成一条 + 版本历史（手动触发一次即可，可重复执行）"""
    return filearchive.merge_duplicates()


@app.get("/api/files/shelf", dependencies=[api])
def files_for_shelf():
    """Mac 端用：哪些文件要放进书架「客户分析报告」的哪个客户分组"""
    return db.query("SELECT f.id, f.title, f.filename, f.sha256, f.project, f.created_at, f.updated_at, "
                    "f.shelf_state, c.name AS client_name FROM files f JOIN clients c ON c.id=f.client_id "
                    "WHERE f.deleted=0 AND c.deleted=0 AND f.filename IS NOT NULL ORDER BY f.created_at")


class ShelfReport(BaseModel):
    published: list[str] = []
    failed: list[str] = []
    error: str | None = None


@app.post("/api/files/shelf/report", dependencies=[api])
def files_shelf_report(body: ShelfReport):
    """Mac 端发布完书架后回报结果（不改 updated_at，免得文件列表顺序乱跳）"""
    for fid in body.published:
        db.execute("UPDATE files SET shelf_state='published', shelf_error=NULL WHERE id=? AND client_id IS NOT NULL", (fid,))
    for fid in body.failed:
        db.execute("UPDATE files SET shelf_state='failed', shelf_error=? WHERE id=? AND client_id IS NOT NULL",
                   ((body.error or "")[-500:], fid))
    return {"ok": True}


def _file_or_404(fid: str) -> dict:
    f = db.one("SELECT * FROM files WHERE id=? AND deleted=0", (fid,))
    if not f:
        raise HTTPException(404, "文件不存在")
    return f


class FilePatch(BaseModel):
    title: str | None = None
    client_id: str | None = None  # 空字符串 = 从客户分析报告里拿掉
    dismiss_suggest: str | None = None  # 不要再建议这个客户


@app.patch("/api/files/{fid}", dependencies=[api])
def patch_file(fid: str, body: FilePatch):
    f = _file_or_404(fid)
    data = body.model_dump(exclude_none=True)
    if "client_id" in data:
        if data["client_id"]:
            _client_or_404(data["client_id"])
        else:
            data["client_id"] = None
        if data["client_id"] != f["client_id"]:
            data["shelf_state"] = "pending" if data["client_id"] else None
            data["shelf_error"] = None
    if "dismiss_suggest" in data:
        ids = [x for x in (f["suggest_dismissed"] or "").split(",") if x]
        data["suggest_dismissed"] = ",".join(ids + [data.pop("dismiss_suggest")])
    if "title" in data and not data["title"].strip():
        raise HTTPException(400, "标题不能为空")
    db.update("files", fid, data)
    return _file_out(_file_or_404(fid))


@app.get("/api/files/{fid}/download", dependencies=[api])
def download_file(fid: str):
    f = _file_or_404(fid)
    if not f["filename"]:
        raise HTTPException(404, "这是一条链接，没有文件")
    return FileResponse(config.FILES_DIR / f["filename"], media_type=f["mime"] or "application/octet-stream",
                        filename=f["title"])


def file_view_path(fid: str, hours: int = 12) -> str:
    """浏览器打开用的限时签名链接（相对服务根地址）"""
    exp = int(datetime.now().timestamp()) + hours * 3600
    sig = hmac.new(config.SIGN_SECRET.encode(), f"file:{fid}:{exp}".encode(), hashlib.sha256).hexdigest()[:32]
    return f"/public/files/{fid}?exp={exp}&sig={sig}"


@app.post("/api/files/{fid}/view-link", dependencies=[api])
def file_view_link(fid: str):
    f = _file_or_404(fid)
    if not f["filename"]:
        return {"url": f["origin_url"]}
    return {"path": file_view_path(fid)}


@app.get("/public/files/{fid}")
def public_file_view(fid: str, exp: int, sig: str):
    good = hmac.new(config.SIGN_SECRET.encode(), f"file:{fid}:{exp}".encode(), hashlib.sha256).hexdigest()[:32]
    if not hmac.compare_digest(sig, good) or exp < datetime.now().timestamp():
        raise HTTPException(403, "链接已过期，请回艾米重新打开")
    f = _file_or_404(fid)
    if not f["filename"]:
        raise HTTPException(404, "这是一条链接，没有文件")
    p = config.FILES_DIR / f["filename"]
    ext = _ext(f["filename"])
    if ext in files_view.INLINE_MIME:
        return FileResponse(p, media_type=files_view.INLINE_MIME[ext], content_disposition_type="inline",
                            filename=f["title"])
    try:
        page = files_view.render(p, f["title"])
    except Exception:  # noqa: BLE001
        log.exception("预览失败 %s", fid)
        page = None
    if page is None:
        return FileResponse(p, media_type=f["mime"] or "application/octet-stream", filename=f["title"])
    return HTMLResponse(page)


def _version_or_404(fid: str, vid: str) -> dict:
    v = db.one("SELECT * FROM file_versions WHERE id=? AND file_id=?", (vid, fid))
    if not v:
        raise HTTPException(404, "没有这个版本")
    return v


@app.get("/api/files/{fid}/versions", dependencies=[api])
def file_versions(fid: str):
    return filearchive.list_versions(_file_or_404(fid))


@app.get("/api/files/{fid}/versions/{vid}/download", dependencies=[api])
def download_file_version(fid: str, vid: str):
    f, v = _file_or_404(fid), _version_or_404(fid, vid)
    return FileResponse(config.FILES_DIR / v["filename"], media_type=f["mime"] or "application/octet-stream",
                        filename=v["title"] or f["title"])


@app.get("/api/files/{fid}/versions/{vid}/diff", dependencies=[api])
def file_version_diff(fid: str, vid: str):
    return filearchive.diff_with_current(_file_or_404(fid), _version_or_404(fid, vid))


@app.post("/api/files/{fid}/versions/{vid}/restore", dependencies=[api])
def restore_file_version(fid: str, vid: str):
    filearchive.restore(_file_or_404(fid), _version_or_404(fid, vid))
    return _file_out(_file_or_404(fid))


@app.delete("/api/files/{fid}", dependencies=[api])
def delete_file(fid: str):
    _file_or_404(fid)
    db.update("files", fid, {"deleted": 1})
    return {"ok": True}


# ================================================================ 记账 AI（只收商户名 / 月度汇总，不存任何账单数据）

class LedgerClassifyIn(BaseModel):
    lines: list[str]


@app.post("/api/ledger/classify", dependencies=[api])
async def ledger_classify(body: LedgerClassifyIn):
    if not body.lines or len(body.lines) > 60:
        raise HTTPException(400, "一次 1~60 个商户")
    try:
        data = await bailian.chat_json([{"role": "system", "content": prompts.LEDGER_CLASSIFY_SYSTEM},
                                        {"role": "user", "content": "\n".join(body.lines)}], temperature=0.2)
    except bailian.BailianError as e:
        raise HTTPException(502, str(e))
    return {k: v for k, v in data.items() if isinstance(v, str)}


class LedgerReviewIn(BaseModel):
    summary: str


@app.post("/api/ledger/review", dependencies=[api])
async def ledger_review(body: LedgerReviewIn):
    if len(body.summary) > 20000:
        raise HTTPException(400, "汇总太长")
    try:
        data = await bailian.chat_json([{"role": "system", "content": prompts.LEDGER_REVIEW_SYSTEM},
                                        {"role": "user", "content": body.summary}], temperature=0.3)
    except bailian.BailianError as e:
        raise HTTPException(502, str(e))
    items = [str(x).strip() for x in (data.get("items") or []) if str(x).strip()]
    # 模型偶尔会编造汇总里没有的商户：引号里的名字必须真实出现在汇总里，否则丢掉这条
    quoted = re.compile(r"[‘'「“\"]([^’'」”\"]{2,30})[’'」”\"]")
    items = [i for i in items if all(q in body.summary for q in quoted.findall(i))]
    return {"items": items[:6]}


# ================================================================ 截图 / 剪贴板：一键处理

@app.post("/api/assistant/process", dependencies=[api])
async def process_material(
    intent: Literal["auto", "ledger", "summary", "translate"] = Form(...),
    text: str | None = Form(None),
    image: UploadFile | None = File(None),
    title: str = Form("截图"),
):
    """intent：ledger 识别收支 / summary 总结 / translate 翻译。
    图片直接交给视觉模型；文字直接交给文本模型。"""
    import base64
    if image is None and not (text or "").strip():
        raise HTTPException(400, "需要截图或文字")
    img_part = None
    if image is not None:
        raw = await image.read()
        if len(raw) > 8 * 1024 ** 2:
            raise HTTPException(413, "图片太大")
        mime = image.content_type or "image/png"
        img_part = {"type": "image_url", "image_url": {"url": f"data:{mime};base64,{base64.b64encode(raw).decode()}"}}

    async def ask(system: str, *, as_json: bool = False):
        if img_part:
            msgs = [{"role": "system", "content": system},
                    {"role": "user", "content": [img_part, {"type": "text", "text": "请处理这张截图。"}]}]
            model = config.VL_MODEL
        else:
            msgs = [{"role": "system", "content": system}, {"role": "user", "content": text}]
            model = None
        if as_json and not img_part:
            return await bailian.chat_json(msgs, model=model)
        if as_json:  # 视觉模型不支持 json_object 模式：自己从回复里取 JSON
            raw = await bailian.chat(msgs, model=model)
            try:
                return json.loads(raw[raw.find("{"):raw.rfind("}") + 1])
            except ValueError:
                raise bailian.BailianError(f"识别结果不是 JSON：{raw[:200]}")
        return await bailian.chat(msgs, model=model)

    try:
        if intent == "auto":
            data = await ask(prompts.AUTO_SYSTEM, as_json=True)
            kind = data.get("kind") or "info"
            out = {"kind": kind, "items": data.get("items") or [], "summary": data.get("summary") or ""}
            return out
        if intent == "ledger":
            data = await ask(prompts.PROCESS_LEDGER_SYSTEM, as_json=True)
            return {"items": data.get("items") or []}
        system = prompts.PROCESS_SUMMARY_SYSTEM if intent == "summary" else prompts.PROCESS_TRANSLATE_SYSTEM
        return {"markdown": await ask(system)}
    except bailian.BailianError as e:
        raise HTTPException(502, str(e))
