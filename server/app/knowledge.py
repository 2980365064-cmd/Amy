"""统一问答：一次提问，同时检索录音（报告 + 逐字稿）、客户档案、归档文件正文、待办、生日、书架。

单用户、数据量小，不上向量库：按字二元组 + IDF 加权打分，内存里算。
分块带 (类型, id, 标题, 日期)，回答里的 [编号] 能回到具体来源，App 点开直接跳转。
"""
import math
import re
from dataclasses import dataclass
from datetime import datetime

from . import bailian, books, config, db, files_view, prompts

TRANSCRIPT_WINDOW = 900      # 逐字稿每块字数
FILE_WINDOW = 1500           # 文件正文每块字数
FILE_MAX_CHARS = 60000       # 单个文件最多读多少字
MAX_PER_SOURCE = 3           # 同一个来源最多取几块，避免一份长文件占满上下文
LABELS = {"recording": "录音", "client": "客户", "file": "文件", "todo": "待办", "birthday": "生日", "book": "书架"}


@dataclass
class Chunk:
    type: str
    id: str          # 来源 id（书架为文档路径）
    title: str
    label: str       # 小节名 / 时间段
    text: str
    date: str = ""   # YYYY-MM-DD，可为空
    key: str = ""    # 缓存 key（含版本）


# ---------------------------------------------------------------- 分块

def _split_md(md: str) -> list[tuple[str, str]]:
    """按 ## / ### 标题切；开头没有标题的部分叫“概要”"""
    parts, title, buf = [], "概要", []
    for line in md.splitlines():
        if re.match(r"^#{2,3} ", line):
            if "".join(buf).strip():
                parts.append((title, "\n".join(buf).strip()))
            title, buf = line.lstrip("# ").strip(), []
        else:
            buf.append(line)
    if "".join(buf).strip():
        parts.append((title, "\n".join(buf).strip()))
    return parts


def _windows(text: str, size: int) -> list[str]:
    out, cur = [], ""
    for para in text.split("\n"):
        while len(para) > size:  # 超长单段硬切
            if cur:
                out.append(cur)
                cur = ""
            out.append(para[:size])
            para = para[size:]
        if len(cur) + len(para) > size and cur:
            out.append(cur)
            cur = ""
        cur += para + "\n"
    if cur.strip():
        out.append(cur)
    return out


def _mmss(sec) -> str:
    sec = int(sec or 0)
    return f"{sec // 60:02d}:{sec % 60:02d}"


def _recording_chunks() -> list[Chunk]:
    out = []
    for r in db.query("SELECT id, title, started_at, created_at, updated_at, report, transcript FROM recordings "
                      "WHERE status='done'", (), ("transcript",)):
        date = (r["started_at"] or r["created_at"] or "")[:10]
        ver = r["updated_at"]
        for title, text in _split_md(r["report"] or ""):
            out.append(Chunk("recording", r["id"], r["title"], f"报告 · {title}", text, date, f"rec:{r['id']}:r:{title}:{ver}"))
        # 逐字稿：按时间顺序拼成“[mm:ss] 说话人：内容”，再切块
        segs = r["transcript"] or []
        lines = [f"[{_mmss(s.get('start'))}] {s.get('speaker', '')}：{s.get('text', '')}" for s in segs if s.get("text")]
        for i, w in enumerate(_windows("\n".join(lines), TRANSCRIPT_WINDOW)):
            m = re.match(r"\[(\d\d:\d\d)\]", w)
            out.append(Chunk("recording", r["id"], r["title"], f"逐字稿 {m.group(1) if m else ''}", w, date,
                             f"rec:{r['id']}:t:{i}:{ver}"))
    return out


def _client_chunks() -> list[Chunk]:
    out = []
    for c in db.query("SELECT id, name, note, profile, updated_at FROM clients WHERE deleted=0"):
        date = (c["updated_at"] or "")[:10]
        if c["note"]:
            out.append(Chunk("client", c["id"], c["name"], "我的备注", c["note"], date, f"cli:{c['id']}:n:{c['updated_at']}"))
        for title, text in _split_md(c["profile"] or ""):
            out.append(Chunk("client", c["id"], c["name"], f"档案 · {title}", text, date, f"cli:{c['id']}:p:{title}:{c['updated_at']}"))
    return out


_file_cache: dict[str, str] = {}


def _file_body(f: dict) -> str:
    if f.get("content"):          # 上传时已抽取
        return f["content"][:FILE_MAX_CHARS]
    key = f["sha256"] or f["id"]
    if key not in _file_cache:
        body = ""
        if f["filename"]:
            try:
                body = files_view.to_markdown(config.FILES_DIR / f["filename"])[:FILE_MAX_CHARS]
            except Exception:  # noqa: BLE001  坏文件当没正文
                pass
        _file_cache[key] = body
    return _file_cache[key]


def _file_chunks() -> list[Chunk]:
    out = []
    for f in db.query("SELECT * FROM files WHERE deleted=0"):
        date = (f["created_at"] or "")[:10]
        head = f"{f['title']}  {f.get('project') or ''}  {f.get('original_path') or ''}"
        out.append(Chunk("file", f["id"], f["title"], "文件信息", head, date, f"file:{f['id']}:h"))
        key = f["sha256"] or f["id"]
        for i, w in enumerate(_windows(_file_body(f), FILE_WINDOW)):
            out.append(Chunk("file", f["id"], f["title"], f"正文 第{i + 1}段", w, date, f"file:{key}:{i}"))
    return out


def _list_chunks(kind: str, rows: list[str], title: str, ver: str) -> list[Chunk]:
    return [Chunk(kind, kind, title, f"第{i // 20 + 1}组", "\n".join(rows[i:i + 20]), "", f"{kind}:{i}:{ver}")
            for i in range(0, len(rows), 20)]


def _todo_chunks() -> list[Chunk]:
    rows = []
    for t in db.query("SELECT * FROM todos WHERE deleted=0 ORDER BY status, due_at"):
        due = f"，截止 {t['due_at'][:16]}" if t["due_at"] else ""
        rows.append(f"- [{'已完成' if t['status'] == 'done' else '未完成'}] {t['title']}{due}"
                    + (f"。备注：{t['notes']}" if t["notes"] else "")
                    + (f"（来源原话：{t['source_hint']}）" if t["source_hint"] else ""))
    return _list_chunks("todo", rows, "待办清单", str(len(rows)) + (rows[0][:20] if rows else ""))


def _birthday_chunks() -> list[Chunk]:
    rows = []
    for b in db.query("SELECT * FROM birthdays WHERE deleted=0"):
        cal = "农历" if b["calendar"] == "lunar" else "公历"
        rows.append(f"- {b['name']}（{b['relation']}）{cal}{b['month']}月{b['day']}日"
                    + (f"，{b['birth_year']}年生" if b["birth_year"] else "")
                    + (f"。备注：{b['note']}" if b["note"] else ""))
    return _list_chunks("birthday", rows, "家人生日", str(len(rows)))


def _book_chunks() -> list[Chunk]:
    out = []
    for d in books.all_docs():
        for title, text in d.sections:
            out.append(Chunk("book", d.path, d.title, title, text[:4000], d.date or "", f"book:{d.path}:{title}"))
    return out


def all_chunks() -> list[Chunk]:
    out: list[Chunk] = []
    for f in (_recording_chunks, _client_chunks, _file_chunks, _todo_chunks, _birthday_chunks, _book_chunks):
        try:
            out += f()
        except Exception:  # noqa: BLE001  某个来源出问题不拖垮整个问答
            import logging
            logging.getLogger(__name__).exception("读取知识来源失败 %s", f.__name__)
    return out


# ---------------------------------------------------------------- 检索

_STOP = re.compile(r"[\s，。！？、；：“”‘’（）()\[\]【】,.!?;:\"'《》\-—·]+")
_gram_cache: dict[str, set[str]] = {}


def _grams(s: str) -> set[str]:
    s = _STOP.sub("", s.lower())
    return {s[i:i + 2] for i in range(len(s) - 1)}


def _chunk_grams(c: Chunk) -> set[str]:
    if c.key not in _gram_cache:
        if len(_gram_cache) > 50000:
            _gram_cache.clear()
        _gram_cache[c.key] = _grams(c.text[:FILE_WINDOW + 300])
    return _gram_cache[c.key]


def _age_days(date: str) -> float | None:
    try:
        return (datetime.now() - datetime.strptime(date, "%Y-%m-%d")).days
    except ValueError:
        return None


def search(question: str, chunks: list[Chunk] | None = None, k: int = 10, budget: int = 16000) -> list[Chunk]:
    chunks = all_chunks() if chunks is None else chunks
    q = _grams(question)
    if not q or not chunks:
        return []
    grams = [_chunk_grams(c) for c in chunks]
    df: dict[str, int] = {}
    for g in grams:
        for x in g & q:
            df[x] = df.get(x, 0) + 1
    n = len(chunks)
    idf = {x: math.log((n + 1) / (df.get(x, 0) + 1)) + 0.3 for x in q}   # 越稀有的字组越能说明问题
    q_weight = sum(idf.values())
    scored = []
    for c, g in zip(chunks, grams):
        body = sum(idf[x] for x in q & g) / q_weight
        head = _grams(c.title + c.label)
        title = sum(idf[x] for x in q & head) / q_weight
        s = body + 1.5 * title
        if s <= 0:
            continue
        age = _age_days(c.date)
        if age is not None:          # 同等相关时，近的略优先
            s *= 1 + 0.15 * math.exp(-max(age, 0) / 60)
        scored.append((s, c))
    scored.sort(key=lambda x: -x[0])
    out, used, per = [], 0, {}
    for s, c in scored:
        if len(out) >= k or used > budget:
            break
        sk = (c.type, c.id)
        if per.get(sk, 0) >= MAX_PER_SOURCE:
            continue
        per[sk] = per.get(sk, 0) + 1
        out.append(c)
        used += len(c.text)
    return out


# ---------------------------------------------------------------- 问答

def _format(i: int, c: Chunk) -> str:
    head = f"[{i}] 〔{LABELS[c.type]}〕{c.title} · {c.label}" + (f" · {c.date}" if c.date else "")
    return f"{head}\n{c.text[:4000]}"


async def ask(question: str, history: list[dict] | None = None) -> dict:
    history = (history or [])[-4:]
    # 追问常常省略主语（“那他上次怎么说的”），检索时把上一问带上
    query = " ".join([h.get("q", "") for h in history[-1:]] + [question])
    hits = search(query)
    if not hits:
        return {"answer": "没找到相关的内容。录音、文件、客户档案里都没有提到。", "sources": []}
    material = "\n\n".join(_format(i + 1, c) for i, c in enumerate(hits))
    messages = [{"role": "system", "content": prompts.ASK_SYSTEM.format(today=datetime.now().strftime("%Y-%m-%d %A"))}]
    for h in history:
        messages += [{"role": "user", "content": h.get("q", "")}, {"role": "assistant", "content": h.get("a", "")}]
    messages.append({"role": "user", "content": f"问题：{question}\n\n资料：\n{material}"})
    answer = await bailian.chat(messages, temperature=0.2)

    sources, seen = [], set()
    for i, c in enumerate(hits):
        if f"[{i + 1}]" not in answer:
            continue
        s = {"n": i + 1, "type": c.type, "type_label": LABELS[c.type], "id": c.id, "title": c.title, "section": c.label,
             "date": c.date}
        if c.type == "book":
            d = books.get_doc(c.id)
            if d:
                s.update(d.brief())
                s.update(n=i + 1, type="book", section=c.label)
        if (c.type, c.id, c.label) not in seen:
            seen.add((c.type, c.id, c.label))
            sources.append(s)
    return {"answer": answer, "sources": sources}


def stats() -> dict:
    """各来源现在有多少可检索内容，给 App 的空状态用"""
    n: dict[str, int] = {}
    for c in all_chunks():
        n[c.type] = n.get(c.type, 0) + 1
    return {LABELS[k]: v for k, v in n.items()}
